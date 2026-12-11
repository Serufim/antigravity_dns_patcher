using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class DnsWireTests
{
    [Fact]
    public void ValidateDohEndpoint_AcceptsValidHttps_AndNormalizesHost()
    {
        var (host, url) = DnsWire.ValidateDohEndpoint("https://DNS.Zapret.Moe/dns-query/key1");
        Assert.Equal("dns.zapret.moe", host);
        Assert.Equal("https://DNS.Zapret.Moe/dns-query/key1", url);
    }

    [Theory]
    [InlineData("http://dns.zapret.moe/dns-query")]
    [InlineData("https://dns.zapret.moe:8443/dns-query")]
    [InlineData("https://user@dns.zapret.moe/dns-query")]
    [InlineData("https://dns.zapret.moe/dns-query?a=1")]
    [InlineData("https://dns.zapret.moe/dns-query#frag")]
    [InlineData("https://dns.zapret.moe/dns query")]
    public void ValidateDohEndpoint_RejectsInvalidUrls(string raw)
    {
        Assert.Throws<DnsWireException>(() => DnsWire.ValidateDohEndpoint(raw));
    }

    [Theory]
    [InlineData("0.0.0.1", false)]
    [InlineData("10.0.0.1", false)]
    [InlineData("100.64.0.1", false)]
    [InlineData("127.0.0.1", false)]
    [InlineData("169.254.1.1", false)]
    [InlineData("172.16.0.1", false)]
    [InlineData("192.0.0.1", false)]
    [InlineData("192.0.2.1", false)]
    [InlineData("192.88.99.1", false)]
    [InlineData("192.168.1.1", false)]
    [InlineData("198.18.0.1", false)]
    [InlineData("198.51.100.1", false)]
    [InlineData("203.0.113.1", false)]
    [InlineData("224.0.0.1", false)]
    [InlineData("240.0.0.1", false)]
    [InlineData("010.0.0.1", false)]
    [InlineData("185.4.64.180", true)]
    [InlineData("8.8.8.8", true)]
    public void IsPublicIPv4_FiltersAllReservedRanges(string ip, bool expected)
    {
        Assert.Equal(expected, DnsWire.IsPublicIPv4(ip));
    }

    [Fact]
    public void ParseDnsAnswers_ParsesCnameAndPublicA_ExcludesPrivateA()
    {
        ushort id = 0x1234;
        var domain = "daily-cloudcode-pa.googleapis.com";
        var query = DnsWire.BuildDnsQuery(domain, id);

        using var ms = new MemoryStream();
        ms.Write(query);
        var buf = ms.ToArray();
        // Set response flags QR=1, RD=1, RA=1 (0x8180) and ANCOUNT=3
        buf[2] = 0x81;
        buf[3] = 0x80;
        buf[7] = 3;

        using var resp = new MemoryStream();
        resp.Write(buf);

        // RR1: CNAME from question pointer 0xC00C -> target "proxy.example.net"
        resp.Write([0xC0, 0x0C, 0x00, 0x05, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C]);
        byte[] target = [5, (byte)'p', (byte)'r', (byte)'o', (byte)'x', (byte)'y', 7, (byte)'e', (byte)'x', (byte)'a', (byte)'m', (byte)'p', (byte)'l', (byte)'e', 3, (byte)'n', (byte)'e', (byte)'t', 0];
        resp.Write([(byte)(target.Length >> 8), (byte)(target.Length & 0xFF)]);
        int targetOffset = (int)resp.Position;
        resp.Write(target);

        // RR2: A record for targetOffset -> 185.4.64.180 (public)
        resp.Write([(byte)(0xC0 | (targetOffset >> 8)), (byte)(targetOffset & 0xFF)]);
        resp.Write([0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04, 185, 4, 64, 180]);

        // RR3: A record for targetOffset -> 127.0.0.1 (private, must be filtered)
        resp.Write([(byte)(0xC0 | (targetOffset >> 8)), (byte)(targetOffset & 0xFF)]);
        resp.Write([0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04, 127, 0, 0, 1]);

        var ips = DnsWire.ParseDnsAnswers(resp.ToArray(), domain, id);
        Assert.Equal(new[] { "185.4.64.180" }, ips);
    }

    [Fact]
    public void ParseDnsAnswers_RejectsPointerLoop()
    {
        ushort id = 0x55AA;
        var packet = new byte[]
        {
            0x55, 0xAA, 0x81, 0x80, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xC0, 0x0C, // self-referencing pointer at offset 12
            0x00, 0x01, 0x00, 0x01
        };

        Assert.Throws<DnsWireException>(() => DnsWire.ParseDnsAnswers(packet, "a.b", id));
    }

    [Fact]
    public void ParseDnsAnswers_RejectsTruncatedPacket()
    {
        Assert.Throws<DnsWireException>(() => DnsWire.ParseDnsAnswers([1, 2, 3], "a.b", 1));
    }
}
