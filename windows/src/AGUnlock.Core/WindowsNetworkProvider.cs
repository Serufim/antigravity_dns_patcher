using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace AGUnlock.Core;

public sealed record NetworkSnapshot(
    string Mode,
    string PhysicalInterface,
    string PhysicalSourceIp,
    string DefaultInterface,
    string DefaultGateway)
{
    public string? ProbeSourceIp => Mode == "direct" ? PhysicalSourceIp : null;
}

public interface INetworkProvider
{
    Task<NetworkSnapshot> CaptureAsync(string requestedMode = "auto", CancellationToken ct = default);
    Task<NetworkSnapshot?> TryCaptureAsync(string requestedMode = "auto", CancellationToken ct = default);
    Task<bool> RouteMatchesAsync(NetworkSnapshot network, string ip, CancellationToken ct = default);
}

public sealed class WindowsNetworkProvider : INetworkProvider
{
    private static readonly string[] TunnelTokens =
    [
        "utun", "tun", "tap", "wintun", "wireguard", "openvpn", "ppp", "vpn", "tailscale", "zerotier", "anyconnect", "ipsec"
    ];

    public static bool IsTunnelAdapter(NetworkInterface nic)
    {
        if (nic.NetworkInterfaceType is NetworkInterfaceType.Tunnel or NetworkInterfaceType.Ppp)
        {
            return true;
        }
        var combined = $"{nic.Name} {nic.Description}".ToLowerInvariant();
        foreach (var token in TunnelTokens)
        {
            if (combined.Contains(token, StringComparison.Ordinal))
            {
                return true;
            }
        }
        return false;
    }

    public Task<NetworkSnapshot> CaptureAsync(string requestedMode = "auto", CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        var interfaces = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .ToList();

        var defaultIfIndex = GetBestInterfaceIndex("8.8.8.8");
        var defaultNic = interfaces.FirstOrDefault(n => GetInterfaceIndex(n) == defaultIfIndex)
            ?? interfaces.FirstOrDefault(n => HasIpv4Gateway(n));

        if (defaultNic == null)
        {
            throw new EngineException("Маршрут по умолчанию не найден");
        }

        var physicalNic = !IsTunnelAdapter(defaultNic)
            ? defaultNic
            : interfaces.FirstOrDefault(n => !IsTunnelAdapter(n) && HasIpv4Gateway(n) && GetIpv4Address(n) != null)
              ?? interfaces.FirstOrDefault(n => !IsTunnelAdapter(n) && GetIpv4Address(n) != null);

        if (physicalNic == null)
        {
            throw new EngineException("Не найден физический сетевой интерфейс");
        }

        var sourceIp = GetIpv4Address(physicalNic);
        if (string.IsNullOrEmpty(sourceIp))
        {
            throw new EngineException($"Нет локального IP на интерфейсе {physicalNic.Name}");
        }

        bool isTunnelDefault = IsTunnelAdapter(defaultNic);
        string resolvedMode = requestedMode == "auto"
            ? (isTunnelDefault ? "vpn" : "direct")
            : requestedMode;

        if (resolvedMode == "vpn" && !isTunnelDefault)
        {
            throw new EngineException("Режим vpn требует активного туннеля");
        }

        var gateway = GetIpv4Gateway(defaultNic) ?? string.Empty;
        return Task.FromResult(new NetworkSnapshot(
            resolvedMode,
            physicalNic.Id,
            sourceIp,
            defaultNic.Id,
            gateway));
    }

    public async Task<NetworkSnapshot?> TryCaptureAsync(string requestedMode = "auto", CancellationToken ct = default)
    {
        try
        {
            return await CaptureAsync(requestedMode, ct).ConfigureAwait(false);
        }
        catch
        {
            return null;
        }
    }

    public Task<bool> RouteMatchesAsync(NetworkSnapshot network, string ip, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        try
        {
            int bestIdx = GetBestInterfaceIndex(ip);
            string expectedId = network.Mode == "direct" ? network.PhysicalInterface : network.DefaultInterface;
            var expectedNic = NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n => n.Id == expectedId);
            if (expectedNic == null)
            {
                return Task.FromResult(false);
            }
            return Task.FromResult(GetInterfaceIndex(expectedNic) == bestIdx);
        }
        catch
        {
            return Task.FromResult(false);
        }
    }

    private static int GetInterfaceIndex(NetworkInterface nic)
    {
        try
        {
            return nic.GetIPProperties().GetIPv4Properties().Index;
        }
        catch
        {
            return -1;
        }
    }

    private static bool HasIpv4Gateway(NetworkInterface nic)
    {
        try
        {
            return nic.GetIPProperties().GatewayAddresses
                .Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.Any.Equals(g.Address));
        }
        catch
        {
            return false;
        }
    }

    private static string? GetIpv4Gateway(NetworkInterface nic)
    {
        try
        {
            return nic.GetIPProperties().GatewayAddresses
                .FirstOrDefault(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.Any.Equals(g.Address))
                ?.Address.ToString();
        }
        catch
        {
            return null;
        }
    }

    private static string? GetIpv4Address(NetworkInterface nic)
    {
        try
        {
            return nic.GetIPProperties().UnicastAddresses
                .FirstOrDefault(a => a.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a.Address))
                ?.Address.ToString();
        }
        catch
        {
            return null;
        }
    }

    private static int GetBestInterfaceIndex(string ip)
    {
        if (!OperatingSystem.IsWindows())
        {
            throw new PlatformNotSupportedException("GetBestInterfaceEx поддерживается только на Windows");
        }
        if (!IPAddress.TryParse(ip, out var addr) || addr.AddressFamily != AddressFamily.InterNetwork)
        {
            throw new EngineException($"Неверный IPv4-адрес: {ip}");
        }

        var sa = new SockAddrIn
        {
            sin_family = 2, // AF_INET
            sin_port = 0,
            sin_addr = BitConverter.ToUInt32(addr.GetAddressBytes(), 0)
        };

        int rc = GetBestInterfaceEx(ref sa, out int index);
        if (rc != 0)
        {
            throw new EngineException($"GetBestInterfaceEx завершился с ошибкой: {rc}");
        }
        return index;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SockAddrIn
    {
        public short sin_family;
        public ushort sin_port;
        public uint sin_addr;
        public long sin_zero;
    }

    [DllImport("iphlpapi.dll")]
    private static extern int GetBestInterfaceEx(ref SockAddrIn destAddr, out int bestIfIndex);
}
