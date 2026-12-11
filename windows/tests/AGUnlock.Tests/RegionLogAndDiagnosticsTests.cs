using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class RegionLogAndDiagnosticsTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"ag-diag-{Guid.NewGuid():N}");

    public RegionLogAndDiagnosticsTests()
    {
        Directory.CreateDirectory(_tempDir);
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void RegionLogMonitor_DetectsNewFailure_AndHandlesTruncation()
    {
        var logPath = Path.Combine(_tempDir, "language_server.log");
        File.WriteAllText(logPath, "old User location is not supported for the API use FAILED_PRECONDITION\n");

        var monitor = new RegionLogMonitor(logPath);
        Assert.False(monitor.Failed());

        File.AppendAllText(logPath, "new line User location is not supported for the API use FAILED_PRECONDITION\n");
        Assert.True(monitor.Failed());
        Assert.False(monitor.Failed());

        // Truncate and write new failure
        File.WriteAllText(logPath, "User location is not supported for the API use FAILED_PRECONDITION\n");
        Assert.True(monitor.Failed());
    }

    [Fact]
    public void RegionLogMonitor_PollDetects503_429_Answer_403AndProxyDrop()
    {
        var logPath = Path.Combine(_tempDir, "language_server_poll.log");
        File.WriteAllText(logPath, "init\n");
        var monitor = new RegionLogMonitor(logPath);

        File.AppendAllText(logPath,
            "UNAVAILABLE (code 503): No capacity available\n" +
            "RESOURCE_EXHAUSTED (code 429)\n" +
            "POST /v1internal:streamGenerateContent?alt=sse Trace: 0x1 ResponseID: resp-1\n" +
            "\"reason\": \"unsupported_location\"\n" +
            "stream reading error: unexpected EOF\n");

        var res = monitor.Poll();
        Assert.True(res.ModelOverloaded503);
        Assert.True(res.QuotaExhausted429);
        Assert.True(res.ModelAnswered);
        Assert.True(res.RegionBlocked);
        Assert.True(res.ProxyDropped);

        File.AppendAllText(logPath,
            "request failed: Post \"https://daily-cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse\": EOF\n");
        var eofRes = monitor.Poll();
        Assert.True(eofRes.ProxyDropped);
        Assert.False(eofRes.ModelAnswered);
    }

    [Fact]
    public void DiscoverWindowsLogPath_FindsIdeLsMainAndNewerCliLogs()
    {
        var roaming = Path.Combine(_tempDir, "Roaming");
        var ideLogDir = Path.Combine(roaming, "Antigravity IDE", "logs", "20261211");
        Directory.CreateDirectory(ideLogDir);
        var lsMain = Path.Combine(ideLogDir, "ls-main.log");
        File.WriteAllText(lsMain, "ide log\n");
        File.SetLastWriteTimeUtc(lsMain, DateTime.UtcNow.AddMinutes(-5));

        var userProfile = Path.Combine(_tempDir, "User");
        var cliLogDir = Path.Combine(userProfile, ".gemini", "antigravity-cli", "log");
        Directory.CreateDirectory(cliLogDir);
        var cliLog = Path.Combine(cliLogDir, "cli-20261211.log");

        var foundIde = RegionLogMonitor.DiscoverWindowsLogPath([roaming], userProfile);
        Assert.Equal(lsMain, foundIde);

        File.WriteAllText(cliLog, "cli log\n");
        File.SetLastWriteTimeUtc(cliLog, DateTime.UtcNow);
        var foundCli = RegionLogMonitor.DiscoverWindowsLogPath([roaming], userProfile);
        Assert.Equal(cliLog, foundCli);
    }

    [Fact]
    public void AntigravityDiagnostics_FormatProxyEnvironment_ReportsConfiguredAndEmpty()
    {
        var none = AntigravityDiagnostics.FormatProxyEnvironment(_ => null);
        Assert.Contains("не заданы", none);

        var set = AntigravityDiagnostics.FormatProxyEnvironment(k => k == "HTTPS_PROXY" ? "http://127.0.0.1:8080" : null);
        Assert.Contains("HTTPS_PROXY=http://127.0.0.1:8080", set);
    }

    [Fact]
    public void AntigravityDiagnostics_CountMarkers_DetectsOriginalAndPatched()
    {
        var binPath = Path.Combine(_tempDir, "language_server.bin");
        File.WriteAllBytes(binPath, "xxineligibleyyinexigiblezzineligible"u8.ToArray());

        var (orig, patched) = AntigravityDiagnostics.CountMarkers(binPath);
        Assert.Equal(2, orig);
        Assert.Equal(1, patched);
    }
}
