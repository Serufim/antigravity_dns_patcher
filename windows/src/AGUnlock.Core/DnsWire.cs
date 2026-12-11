using System.Net;
using System.Net.Sockets;
using System.Text;

namespace AGUnlock.Core;

public sealed class DnsWireException : Exception
{
    public DnsWireException(string message) : base(message) { }
}

public readonly record struct IPv4Cidr(uint Network, uint Mask)
{
    public static bool TryParse(string cidr, out IPv4Cidr result)
    {
        result = default;
        var parts = cidr.Split('/', 2);
        if (parts.Length != 2)
        {
            return false;
        }
        if (!DnsWire.TryParseIPv4UInt32(parts[0], out var ip))
        {
            return false;
        }
        if (!uint.TryParse(parts[1], out var prefix) || prefix > 32)
        {
            return false;
        }
        uint mask = prefix == 0 ? 0u : ~((1u << (32 - (int)prefix)) - 1u);
        result = new IPv4Cidr(ip & mask, mask);
        return true;
    }

    public bool Contains(uint ip) => (ip & Mask) == Network;
}

public static class DnsWire
{
    private static readonly (uint Base, uint Mask)[] BlockedRanges = BuildBlockedRanges();

    private static (uint Base, uint Mask)[] BuildBlockedRanges()
    {
        static uint Ip4(uint a, uint b, uint c, uint d) => (a << 24) | (b << 16) | (c << 8) | d;
        static uint Mask(int prefix) => prefix == 0 ? 0u : ~((1u << (32 - prefix)) - 1u);

        return
        [
            (Ip4(0, 0, 0, 0), Mask(8)),
            (Ip4(10, 0, 0, 0), Mask(8)),
            (Ip4(100, 64, 0, 0), Mask(10)),
            (Ip4(127, 0, 0, 0), Mask(8)),
            (Ip4(169, 254, 0, 0), Mask(16)),
            (Ip4(172, 16, 0, 0), Mask(12)),
            (Ip4(192, 0, 0, 0), Mask(24)),
            (Ip4(192, 0, 2, 0), Mask(24)),
            (Ip4(192, 88, 99, 0), Mask(24)),
            (Ip4(192, 168, 0, 0), Mask(16)),
            (Ip4(198, 18, 0, 0), Mask(15)),
            (Ip4(198, 51, 100, 0), Mask(24)),
            (Ip4(203, 0, 113, 0), Mask(24)),
            (Ip4(224, 0, 0, 0), Mask(4)),
            (Ip4(240, 0, 0, 0), Mask(4)),
        ];
    }

    public static (string Host, string Url) ValidateDohEndpoint(string rawValue)
    {
        const string ErrorMsg = "Нужен полный DoH URL https://имя/путь без параметров, логина и нестандартного порта";
        var url = rawValue.Contains("://", StringComparison.Ordinal)
            ? rawValue
            : $"https://{rawValue}/dns-query";

        foreach (var ch in url)
        {
            if (ch <= 32 || char.IsWhiteSpace(ch))
            {
                throw new DnsWireException(ErrorMsg);
            }
        }

        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) ||
            !string.Equals(uri.Scheme, "https", StringComparison.OrdinalIgnoreCase) ||
            string.IsNullOrEmpty(uri.Host) ||
            !string.IsNullOrEmpty(uri.UserInfo) ||
            !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment) ||
            (uri.Port != 443 && !uri.IsDefaultPort) ||
            !uri.AbsolutePath.StartsWith("/", StringComparison.Ordinal))
        {
            throw new DnsWireException(ErrorMsg);
        }

        return (uri.Host.ToLowerInvariant(), url);
    }

    public static bool TryParseIPv4UInt32(string value, out uint result)
    {
        result = 0;
        var parts = value.Split('.');
        if (parts.Length != 4)
        {
            return false;
        }
        foreach (var part in parts)
        {
            if (part.Length == 0 || part.Length > 3)
            {
                return false;
            }
            if (part.Length > 1 && part[0] == '0')
            {
                return false;
            }
            foreach (var ch in part)
            {
                if (ch < '0' || ch > '9')
                {
                    return false;
                }
            }
        }

        if (!IPAddress.TryParse(value, out var addr) || addr.AddressFamily != AddressFamily.InterNetwork)
        {
            return false;
        }

        Span<byte> bytes = stackalloc byte[4];
        if (!addr.TryWriteBytes(bytes, out int written) || written != 4)
        {
            return false;
        }
        result = ((uint)bytes[0] << 24) | ((uint)bytes[1] << 16) | ((uint)bytes[2] << 8) | bytes[3];
        return true;
    }

    public static bool IsPublicIPv4(string value)
    {
        if (!TryParseIPv4UInt32(value, out var ip))
        {
            return false;
        }
        foreach (var (baseIp, mask) in BlockedRanges)
        {
            if ((ip & mask) == baseIp)
            {
                return false;
            }
        }
        return true;
    }

    public static string Base64UrlNoPad(byte[] data)
    {
        return Convert.ToBase64String(data)
            .Replace('+', '-')
            .Replace('/', '_')
            .TrimEnd('=');
    }

    public static byte[] BuildDnsQuery(string domain, ushort id)
    {
        using var ms = new MemoryStream(64);
        void WriteU16(ushort v)
        {
            ms.WriteByte((byte)(v >> 8));
            ms.WriteByte((byte)(v & 0xFF));
        }

        WriteU16(id);
        WriteU16(0x0100);
        WriteU16(1);
        WriteU16(0);
        WriteU16(0);
        WriteU16(0);

        foreach (var label in domain.Split('.'))
        {
            var bytes = Encoding.UTF8.GetBytes(label);
            if (bytes.Length > 63)
            {
                throw new DnsWireException("DNS: слишком длинная метка домена");
            }
            ms.WriteByte((byte)bytes.Length);
            ms.Write(bytes, 0, bytes.Length);
        }

        ms.WriteByte(0);
        WriteU16(1); // QTYPE A
        WriteU16(1); // QCLASS IN
        return ms.ToArray();
    }

    public static string[] ParseDnsAnswers(byte[] data, string domain, ushort id)
    {
        if (data.Length < 12 || data.Length > 65535)
        {
            throw new DnsWireException("DNS: неверная длина");
        }

        ushort ReadU16(int off) => (ushort)((data[off] << 8) | data[off + 1]);

        var rid = ReadU16(0);
        var flags = ReadU16(2);
        var qd = ReadU16(4);
        var an = ReadU16(6);
        var ns = ReadU16(8);
        var ar = ReadU16(10);

        if (rid != id || (flags & 0x8000) == 0 || (flags & 0x7A0F) != 0 || qd != 1)
        {
            throw new DnsWireException("DNS: неверный ID/flags/rcode/question count");
        }

        (string Name, int NextOffset) ReadName(int start)
        {
            int off = start;
            int? end = null;
            var labels = new List<string>();
            var seen = new HashSet<int>();
            int totalLength = 0;

            for (int step = 0; step < 128; step++)
            {
                if (off >= data.Length || !seen.Add(off))
                {
                    throw new DnsWireException("DNS: цикл/обрезанное имя");
                }
                int n = data[off];
                off++;
                if (n == 0)
                {
                    var name = string.Join('.', labels).ToLowerInvariant();
                    return (name, end ?? off);
                }
                if ((n & 0xC0) == 0xC0)
                {
                    if (off >= data.Length)
                    {
                        throw new DnsWireException("DNS: обрезанный указатель");
                    }
                    end ??= off + 1;
                    off = ((n & 63) << 8) | data[off];
                }
                else
                {
                    if ((n & 0xC0) != 0 || n > 63 || off + n > data.Length)
                    {
                        throw new DnsWireException("DNS: неверная метка");
                    }
                    for (int k = 0; k < n; k++)
                    {
                        if (data[off + k] >= 0x80)
                        {
                            throw new DnsWireException("DNS: неверное имя");
                        }
                    }
                    labels.Add(Encoding.ASCII.GetString(data, off, n));
                    off += n;
                    totalLength += n + (labels.Count > 1 ? 1 : 0);
                    if (totalLength > 253)
                    {
                        throw new DnsWireException("DNS: длинное имя");
                    }
                }
            }

            throw new DnsWireException("DNS: слишком много указателей");
        }

        var (question, qOff) = ReadName(12);
        if (qOff + 4 > data.Length ||
            !string.Equals(question, domain.ToLowerInvariant(), StringComparison.Ordinal) ||
            data[qOff] != 0 || data[qOff + 1] != 1 || data[qOff + 2] != 0 || data[qOff + 3] != 1)
        {
            throw new DnsWireException("DNS: чужой вопрос");
        }

        int offset = qOff + 4;
        var aliases = new Dictionary<string, string>(StringComparer.Ordinal);
        var records = new List<(string Owner, string Ip)>();
        int totalRRs = an + ns + ar;

        for (int index = 0; index < totalRRs; index++)
        {
            var (owner, nextOff) = ReadName(offset);
            offset = nextOff;
            if (offset + 10 > data.Length)
            {
                throw new DnsWireException("DNS: обрезанный RR");
            }
            ushort kind = ReadU16(offset);
            ushort cls = ReadU16(offset + 2);
            ushort size = ReadU16(offset + 8);
            offset += 10;
            if (offset + size > data.Length)
            {
                throw new DnsWireException("DNS: обрезанные данные RR");
            }

            if (index < an && cls == 1)
            {
                if (kind == 5)
                {
                    var (target, stop) = ReadName(offset);
                    if (stop != offset + size || aliases.ContainsKey(owner))
                    {
                        throw new DnsWireException("DNS: неверный CNAME");
                    }
                    aliases[owner] = target;
                }
                else if (kind == 1)
                {
                    if (size != 4)
                    {
                        throw new DnsWireException("DNS: неверная A-запись");
                    }
                    var ip = $"{data[offset]}.{data[offset + 1]}.{data[offset + 2]}.{data[offset + 3]}";
                    records.Add((owner, ip));
                }
            }

            offset += size;
        }

        if (offset != data.Length)
        {
            throw new DnsWireException("DNS: лишние данные");
        }

        var allowed = new HashSet<string>(StringComparer.Ordinal);
        var current = domain.ToLowerInvariant();
        bool resolved = false;
        for (int step = 0; step < 128; step++)
        {
            if (!allowed.Add(current))
            {
                throw new DnsWireException("DNS: цикл CNAME");
            }
            if (aliases.TryGetValue(current, out var next))
            {
                current = next;
            }
            else
            {
                resolved = true;
                break;
            }
        }

        if (!resolved)
        {
            throw new DnsWireException("DNS: длинная цепочка CNAME");
        }

        var result = new SortedSet<string>(StringComparer.Ordinal);
        foreach (var (owner, ip) in records)
        {
            if (allowed.Contains(owner) && IsPublicIPv4(ip))
            {
                result.Add(ip);
            }
        }

        return [.. result];
    }
}
