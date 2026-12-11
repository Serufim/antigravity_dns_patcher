using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class NetworkSnapshotTests
{
    [Fact]
    public void ProbeSourceIp_IsSetOnlyInDirectMode()
    {
        var direct = new NetworkSnapshot("direct", "eth0", "192.168.1.5", "eth0", "192.168.1.1");
        var vpn = new NetworkSnapshot("vpn", "eth0", "192.168.1.5", "tun0", "10.0.0.1");

        Assert.Equal("192.168.1.5", direct.ProbeSourceIp);
        Assert.Null(vpn.ProbeSourceIp);
        Assert.NotEqual(direct, vpn);
    }

    [Fact]
    public async Task IsPlanHealthy_DetectsNetworkChange()
    {
        var netProvider = new FakeNetworkProvider();
        var captured = netProvider.Current;
        netProvider.Current = new NetworkSnapshot("vpn", "eth0", "192.168.1.5", "tun0", "10.0.0.1");

        var client = new FakeDirectHttpClient((_, _, _, _, _) =>
            new DirectHttpResponse(200, "185.4.64.180", 0.01, "text/plain", []));

        var pins = new Dictionary<string, string>
        {
            ["daily-cloudcode-pa.googleapis.com"] = "185.4.64.180",
            ["generativelanguage.googleapis.com"] = "185.4.64.180"
        };

        Assert.False(await DnsEngine.IsPlanHealthyAsync(pins, captured, client, netProvider));
    }
}
