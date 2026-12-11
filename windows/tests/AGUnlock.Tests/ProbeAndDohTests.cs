using System.Text;
using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

internal sealed class FakeDirectHttpClient : IDirectHttpClient
{
    private readonly Func<string, string?, (string Host, string Ip)?, bool, bool, byte[]?, DirectHttpResponse> _handler;

    public int CallCount { get; private set; }

    public FakeDirectHttpClient(Func<string, string?, (string Host, string Ip)?, bool, bool, DirectHttpResponse> handler)
    {
        _handler = (url, src, res, post, isDoh, _) => handler(url, src, res, post, isDoh);
    }

    public FakeDirectHttpClient(Func<string, string?, (string Host, string Ip)?, bool, bool, byte[]?, DirectHttpResponse> handler)
    {
        _handler = handler;
    }

    public Task<DirectHttpResponse> SendAsync(
        string url,
        string? localSourceIp = null,
        (string Host, string Ip)? resolve = null,
        bool postJsonEmpty = false,
        bool isDoh = false,
        byte[]? postBody = null,
        CancellationToken ct = default)
    {
        CallCount++;
        return Task.FromResult(_handler(url, localSourceIp, resolve, postJsonEmpty, isDoh, postBody));
    }
}

public class ProbeAndDohTests
{
    private static readonly NetworkSnapshot DirectNet = new("direct", "Ethernet", "192.168.1.10", "Ethernet", "192.168.1.1");

    [Fact]
    public async Task ProbeEndpoint_CloudCode401Unauthenticated_Succeeds()
    {
        var client = new FakeDirectHttpClient((url, _, resolve, post, _) =>
        {
            Assert.True(post);
            Assert.Equal(("daily-cloudcode-pa.googleapis.com", "185.4.64.180"), resolve);
            return new DirectHttpResponse(
                401,
                "185.4.64.180",
                0.05,
                "application/json",
                Encoding.UTF8.GetBytes("{\"error\":{\"status\":\"UNAUTHENTICATED\"}}"));
        });

        var (ok, elapsed, _) = await DnsEngine.ProbeEndpointAsync(
            "daily-cloudcode-pa.googleapis.com",
            "185.4.64.180",
            DirectNet,
            client,
            stable: false);

        Assert.True(ok);
        Assert.True(elapsed > 0);
        Assert.Equal(1, client.CallCount);
    }

    [Fact]
    public async Task ProbeEndpoint_WrongPeerIp_Fails()
    {
        var client = new FakeDirectHttpClient((_, _, _, _, _) =>
            new DirectHttpResponse(
                401,
                "1.2.3.4",
                0.02,
                "application/json",
                Encoding.UTF8.GetBytes("{\"error\":{\"status\":\"UNAUTHENTICATED\"}}")));

        var (ok, _, reason) = await DnsEngine.ProbeEndpointAsync(
            "daily-cloudcode-pa.googleapis.com",
            "185.4.64.180",
            DirectNet,
            client);

        Assert.False(ok);
        Assert.Contains("peer IP", reason);
    }

    [Fact]
    public async Task ProbeEndpoint_NonJson_Fails()
    {
        var client = new FakeDirectHttpClient((_, _, _, _, _) =>
            new DirectHttpResponse(401, "185.4.64.180", 0.02, "text/html", Encoding.UTF8.GetBytes("<html>denied</html>")));

        var (ok, _, reason) = await DnsEngine.ProbeEndpointAsync(
            "daily-cloudcode-pa.googleapis.com",
            "185.4.64.180",
            DirectNet,
            client);

        Assert.False(ok);
        Assert.Contains("не JSON", reason);
    }

    [Fact]
    public async Task ProbeEndpoint_StableMode_RunsThreeAttempts()
    {
        int n = 0;
        var client = new FakeDirectHttpClient((_, _, _, _, _) =>
        {
            n++;
            return new DirectHttpResponse(200, "185.4.64.180", n * 0.01, "text/plain", []);
        });

        var (ok, elapsed, _) = await DnsEngine.ProbeEndpointAsync(
            "generativelanguage.googleapis.com",
            "185.4.64.180",
            DirectNet,
            client,
            stable: true);

        Assert.True(ok);
        Assert.Equal(3, client.CallCount);
        Assert.Equal(0.03, elapsed, 4);
    }

    [Fact]
    public async Task ResolveWire_ChecksContentTypeAndStatus()
    {
        var client = new FakeDirectHttpClient((url, _, _, _, isDoh) =>
        {
            Assert.True(isDoh);
            return new DirectHttpResponse(200, "188.114.96.12", 0.01, "text/html", []);
        });

        var provider = new DnsProvider("test", "https://dns.example/dns-query", ["188.114.96.12"], "custom");
        var ips = await DnsEngine.ResolveWireAsync("daily-cloudcode-pa.googleapis.com", provider, DirectNet, client);
        Assert.Empty(ips);
    }

    [Fact]
    public async Task ProbeEndpoint_StableMode_RejectsProxyThatDrops64KbPost()
    {
        var client = new FakeDirectHttpClient((_, _, _, _, _, postBody) =>
        {
            if (postBody != null && postBody.Length >= 65536)
            {
                throw new EngineException("EOF");
            }
            return new DirectHttpResponse(
                401,
                "185.4.64.180",
                0.02,
                "application/json",
                Encoding.UTF8.GetBytes("{\"error\":{\"status\":\"UNAUTHENTICATED\"}}"));
        });

        var (ok, _, reason) = await DnsEngine.ProbeEndpointAsync(
            "daily-cloudcode-pa.googleapis.com",
            "185.4.64.180",
            DirectNet,
            client,
            stable: true);

        Assert.False(ok);
        Assert.Contains("Рвёт крупные запросы", reason);
    }

    [Fact]
    public async Task ProbeEndpoint_StableMode_AcceptsProxyPassing64KbPost()
    {
        var client = new FakeDirectHttpClient((_, _, _, _, _, _) =>
            new DirectHttpResponse(
                401,
                "185.4.64.180",
                0.02,
                "application/json",
                Encoding.UTF8.GetBytes("{\"error\":{\"status\":\"UNAUTHENTICATED\"}}")));

        var (ok, _, _) = await DnsEngine.ProbeEndpointAsync(
            "daily-cloudcode-pa.googleapis.com",
            "185.4.64.180",
            DirectNet,
            client,
            stable: true);

        Assert.True(ok);
        Assert.Equal(4, client.CallCount);
    }
}
