using System.Text;
using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class ProviderStoreTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"ag-store-{Guid.NewGuid():N}");

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void SaveCustom_AddsAndRemoves_PreservingBuiltins()
    {
        var store = new ProviderStore(_tempDir);
        var list = store.SaveCustom("https://my.dns.example/dns-query/abc", remove: false);

        Assert.Equal("https://my.dns.example/dns-query/abc", list[0].Url);
        Assert.True(list[0].Custom);
        Assert.Contains(list, p => p.Id == "dns.zapret.moe");

        list = store.SaveCustom("https://my.dns.example/dns-query/abc", remove: true);
        Assert.DoesNotContain(list, p => p.Url == "https://my.dns.example/dns-query/abc");
    }

    [Fact]
    public async Task SyncOnline_FiltersFancyLists_AndPersistsSyncedJson()
    {
        var store = new ProviderStore(_tempDir);
        var netProvider = new FakeNetworkProvider();

        var curatedJson = """
        {
          "version": 1,
          "providers": [
            { "url": "https://dns.zapret.moe/dns-query", "name": "Zapret", "bootstrap": ["188.114.96.12"], "source": "builtin" }
          ]
        }
        """;
        var fancyJson = """
        [
          { "key": "good", "name": "GoodProxy", "doh_endpoints": { "v4": "https://good.dns.example/dns-query" } },
          { "key": "googleonly", "name": "GoogleOnly", "doh_endpoints": { "v4": "https://comss.dns.example/dns-query" } }
        ]
        """;

        var client = new FakeDirectHttpClient((url, _, resolve, _, isDoh) =>
        {
            if (url == Constants.CuratedFeedUrl)
                return new DirectHttpResponse(200, "1.1.1.1", 0.01, "application/json", Encoding.UTF8.GetBytes(curatedJson));
            if (url == Constants.FancyFeedUrl)
                return new DirectHttpResponse(200, "1.1.1.1", 0.01, "application/json", Encoding.UTF8.GetBytes(fancyJson));
            if (url == Constants.GoogleIpRangesUrl)
                return new DirectHttpResponse(200, "1.1.1.1", 0.01, "application/json", Encoding.UTF8.GetBytes("{\"prefixes\":[{\"ipv4Prefix\":\"142.250.0.0/15\"}]}"));
            if (isDoh)
            {
                var host = resolve!.Value.Host;
                if (host is "dns.google" or "cloudflare-dns.com")
                {
                    var qBytes = DnsTestPacketBuilder.DecodeQueryBytes(url);
                    var isCloudCode = Encoding.ASCII.GetString(qBytes).Contains("cloudcode-pa", StringComparison.Ordinal);
                    var ip = isCloudCode ? "142.250.74.14" : "95.216.1.2";
                    return new DirectHttpResponse(200, resolve.Value.Ip, 0.01, "application/dns-message", DnsTestPacketBuilder.BuildAResponse("", url, ip));
                }
                var ans = host == "good.dns.example" ? "185.4.64.180" : "142.250.74.14";
                return new DirectHttpResponse(200, resolve.Value.Ip, 0.01, "application/dns-message", DnsTestPacketBuilder.BuildAResponse("", url, ans));
            }
            return new DirectHttpResponse(404, "1.1.1.1", 0.01, "text/plain", []);
        });

        var (report, providers) = await store.SyncOnlineAsync(client, netProvider, includeFancy: true);

        Assert.Equal(1, report.CuratedCount);
        Assert.Equal(2, report.FancyChecked);
        Assert.Equal(1, report.FancyAdded);
        Assert.Equal(1, report.FancySkippedGoogle);
        Assert.Contains(providers, p => p.Url == "https://good.dns.example/dns-query");
        Assert.DoesNotContain(providers, p => p.Url == "https://comss.dns.example/dns-query");
        Assert.True(File.Exists(store.SyncedFile));
    }
}
