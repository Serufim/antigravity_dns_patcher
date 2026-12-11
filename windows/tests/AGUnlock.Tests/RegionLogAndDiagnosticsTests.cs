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
    public void AntigravityDiagnostics_CountMarkers_DetectsOriginalAndPatched()
    {
        var binPath = Path.Combine(_tempDir, "language_server.bin");
        File.WriteAllBytes(binPath, "xxineligibleyyinexigiblezzineligible"u8.ToArray());

        var (orig, patched) = AntigravityDiagnostics.CountMarkers(binPath);
        Assert.Equal(2, orig);
        Assert.Equal(1, patched);
    }
}
