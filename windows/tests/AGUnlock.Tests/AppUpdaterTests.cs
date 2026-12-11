using System.Security.Cryptography;
using System.Text;
using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class AppUpdaterTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"ag-upd-{Guid.NewGuid():N}");

    public AppUpdaterTests()
    {
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Theory]
    [InlineData("v2.1.0", 2, 1, 0)]
    [InlineData("win-v2.0.1", 2, 0, 1)]
    [InlineData("2.3.4+abc123", 2, 3, 4)]
    public void TryParseSemVer_ParsesSupportedFormats(string raw, int maj, int min, int pat)
    {
        Assert.True(AppUpdater.TryParseSemVer(raw, out var ver));
        Assert.Equal((maj, min, pat), ver);
    }

    [Fact]
    public void IsNewerVersion_ComparesCorrectly()
    {
        Assert.True(AppUpdater.IsNewerVersion("v2.1.0", "2.0.1"));
        Assert.True(AppUpdater.IsNewerVersion("win-v2.0.2", "2.0.1"));
        Assert.False(AppUpdater.IsNewerVersion("v2.0.1", "2.0.1"));
        Assert.False(AppUpdater.IsNewerVersion("v1.9.9", "2.0.0"));
    }

    [Fact]
    public void SelectReleaseFromJson_IgnoresDraftsAndForeignUrls()
    {
        var json = """
        [
          {
            "tag_name": "v9.9.9",
            "draft": true,
            "prerelease": false,
            "html_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/tag/v9.9.9",
            "assets": [
              { "name": "AG-unlock-windows-x64.zip", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v9.9.9/AG-unlock-windows-x64.zip" }
            ]
          },
          {
            "tag_name": "v2.2.0",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/tag/v2.2.0",
            "assets": [
              { "name": "AG-unlock-windows-x64.zip", "browser_download_url": "https://evil.example/AG-unlock-windows-x64.zip" }
            ]
          },
          {
            "tag_name": "v2.1.0",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/tag/v2.1.0",
            "assets": [
              { "name": "AG-unlock-windows-x64.zip", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v2.1.0/AG-unlock-windows-x64.zip" },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v2.1.0/SHA256SUMS.txt" }
            ]
          }
        ]
        """;

        var info = AppUpdater.SelectReleaseFromJson(json, "2.0.1");
        Assert.NotNull(info);
        Assert.Equal("2.1.0", info!.Version);
        Assert.Equal("v2.1.0", info.TagName);
        Assert.NotNull(info.ChecksumsUrl);
    }

    [Fact]
    public void VerifySha256_ValidatesMatchingAndRejectsMismatch()
    {
        var file = Path.Combine(_tempDir, "AG-unlock-windows-x64.zip");
        var data = Encoding.UTF8.GetBytes("test-zip-payload");
        File.WriteAllBytes(file, data);
        var hash = Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();

        Assert.True(AppUpdater.VerifySha256(file, "AG-unlock-windows-x64.zip", $"{hash}  AG-unlock-windows-x64.zip\n"));
        Assert.False(AppUpdater.VerifySha256(file, "AG-unlock-windows-x64.zip", $"{new string('0', 64)}  AG-unlock-windows-x64.zip\n"));
        Assert.False(AppUpdater.VerifySha256(file, "AG-unlock-windows-x64.zip", $"{hash}  other.zip\n"));
    }

    [Fact]
    public void SelectReleaseFromJson_PrefersSetupExeOverPortableZip()
    {
        var json = """
        [
          {
            "tag_name": "v2.2.0",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "AG-unlock-windows-x64.zip", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v2.2.0/AG-unlock-windows-x64.zip" },
              { "name": "AG-unlock-setup-2.2.0-x64.exe", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v2.2.0/AG-unlock-setup-2.2.0-x64.exe" }
            ]
          }
        ]
        """;

        var info = AppUpdater.SelectReleaseFromJson(json, "2.1.2");
        Assert.NotNull(info);
        Assert.Equal("AG-unlock-setup-2.2.0-x64.exe", info!.AssetName);
    }
}
