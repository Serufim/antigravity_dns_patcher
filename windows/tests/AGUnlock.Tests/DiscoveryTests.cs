using System.Net;
using System.Text;
using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

internal sealed class FakeNetworkProvider : INetworkProvider
{
    public NetworkSnapshot Current { get; set; } = new("direct", "eth0", "192.168.1.5", "eth0", "192.168.1.1");
    public Func<string, bool> RouteChecker { get; set; } = _ => true;

    public Task<NetworkSnapshot> CaptureAsync(string requestedMode = "auto", CancellationToken ct = default)
        => Task.FromResult(Current);

    public Task<NetworkSnapshot?> TryCaptureAsync(string requestedMode = "auto", CancellationToken ct = default)
        => Task.FromResult<NetworkSnapshot?>(Current);

    public Task<bool> RouteMatchesAsync(NetworkSnapshot network, string ip, CancellationToken ct = default)
        => Task.FromResult(RouteChecker(ip));
}

internal static class DnsTestPacketBuilder
{
    public static byte[] DecodeQueryBytes(string url)
    {
        var idx = url.IndexOf("?dns=", StringComparison.Ordinal);
        var b64 = url[(idx + 5)..].Replace('-', '+').Replace('_', '/');
        switch (b64.Length % 4)
        {
            case 2: b64 += "=="; break;
            case 3: b64 += "="; break;
        }
        return Convert.FromBase64String(b64);
    }

    public static byte[] BuildAResponse(string domain, string url, string ip)
    {
        var query = DecodeQueryBytes(url);
        ushort id = (ushort)((query[0] << 8) | query[1]);
        var addr = IPAddress.Parse(ip).GetAddressBytes();

        using var ms = new MemoryStream();
        ms.Write(query);
        var buf = ms.ToArray();
        buf[2] = 0x81;
        buf[3] = 0x80;
        buf[7] = 1;

        using var resp = new MemoryStream();
        resp.Write(buf);
        resp.Write([0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04]);
        resp.Write(addr);
        return resp.ToArray();
    }
}

public class DiscoveryTests
{
    [Fact]
    public async Task DiscoverPlan_ExcludesGoogleRangesAndSelectsProxy()
    {
        var netProvider = new FakeNetworkProvider();
        var client = new FakeDirectHttpClient((url, _, resolve, post, isDoh) =>
        {
            if (url == Constants.GoogleIpRangesUrl)
            {
                return new DirectHttpResponse(200, "142.250.1.1", 0.01, "application/json",
                    Encoding.UTF8.GetBytes("{\"prefixes\":[{\"ipv4Prefix\":\"142.250.0.0/15\"}]}"));
            }
            if (isDoh)
            {
                var (host, _) = resolve!.Value;
                bool isRef = host is "dns.google" or "cloudflare-dns.com";
                // Reference returns Google IP 142.250.74.14; proxy provider returns 185.4.64.180
                var answerIp = isRef ? "142.250.74.14" : "185.4.64.180";
                var domain = url.Contains("dns=") ? "daily-cloudcode-pa.googleapis.com" : "";
                // Extract domain from query wire bytes by parsing question
                var qBytes = DnsTestPacketBuilder.BuildAResponse(domain, url, answerIp);
                return new DirectHttpResponse(200, resolve.Value.Ip, 0.01, "application/dns-message", qBytes);
            }
            if (url.Contains("loadCodeAssist"))
            {
                return new DirectHttpResponse(401, resolve!.Value.Ip, 0.03, "application/json",
                    Encoding.UTF8.GetBytes("{\"error\":{\"status\":\"UNAUTHENTICATED\"}}"));
            }
            return new DirectHttpResponse(200, resolve!.Value.Ip, 0.02, "text/plain", []);
        });

        var provider = new DnsProvider("dns.zapret.moe", "https://dns.zapret.moe/dns-query", ["188.114.96.12"], "builtin");
        var plan = await DnsEngine.DiscoverPlanAsync(netProvider.Current, [provider], client, netProvider);

        Assert.Equal("185.4.64.180", plan["daily-cloudcode-pa.googleapis.com"]);
        Assert.Equal("185.4.64.180", plan["generativelanguage.googleapis.com"]);
    }

    [Fact]
    public async Task ProbeProvider_ClassifiesGoogleOnly()
    {
        var net = new NetworkSnapshot("direct", "eth0", "192.168.1.5", "eth0", "192.168.1.1");
        var client = new FakeDirectHttpClient((url, _, resolve, _, isDoh) =>
        {
            if (isDoh)
            {
                var bytes = DnsTestPacketBuilder.BuildAResponse("", url, "142.250.74.14");
                return new DirectHttpResponse(200, resolve!.Value.Ip, 0.01, "application/dns-message", bytes);
            }
            return new DirectHttpResponse(404, "1.1.1.1", 0.01, "text/plain", []);
        });

        var ranges = new List<IPv4Cidr>();
        Assert.True(IPv4Cidr.TryParse("142.250.0.0/15", out var cidr));
        ranges.Add(cidr);

        var refs = new Dictionary<string, HashSet<string>>
        {
            ["daily-cloudcode-pa.googleapis.com"] = ["142.250.74.14"],
            ["generativelanguage.googleapis.com"] = ["142.250.74.14"]
        };

        var provider = new DnsProvider("comss", "https://dns.comss.one/dns-query", ["95.216.1.1"], "synced");
        var res = await DnsEngine.ProbeProviderAsync(provider, net, refs, ranges, client);

        Assert.False(res.Ok);
        Assert.Equal("google_only", res.Status);
    }

    [Fact]
    public async Task IsPlanHealthy_FailsOnRouteMismatch()
    {
        var netProvider = new FakeNetworkProvider { RouteChecker = _ => false };
        var client = new FakeDirectHttpClient((_, _, _, _, _) =>
            new DirectHttpResponse(200, "185.4.64.180", 0.01, "text/plain", []));

        var pins = new Dictionary<string, string>
        {
            ["daily-cloudcode-pa.googleapis.com"] = "185.4.64.180",
            ["generativelanguage.googleapis.com"] = "185.4.64.180"
        };

        Assert.False(await DnsEngine.IsPlanHealthyAsync(pins, netProvider.Current, client, netProvider));
    }
}
