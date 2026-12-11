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
    public void AntigravityDiagnostics_CountMarkers_DetectsOriginalAndPatched()
    {
        var binPath = Path.Combine(_tempDir, "language_server.bin");
        File.WriteAllBytes(binPath, "xxineligibleyyinexigiblezzineligible"u8.ToArray());

        var (orig, patched) = AntigravityDiagnostics.CountMarkers(binPath);
        Assert.Equal(2, orig);
        Assert.Equal(1, patched);
    }
}
