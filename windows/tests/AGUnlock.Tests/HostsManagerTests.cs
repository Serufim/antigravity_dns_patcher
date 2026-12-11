using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class HostsManagerTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"ag-hosts-{Guid.NewGuid():N}");
    private readonly string _hostsPath;

    public HostsManagerTests()
    {
        Directory.CreateDirectory(_tempDir);
        _hostsPath = Path.Combine(_tempDir, "hosts");
        File.WriteAllText(_hostsPath, "# Windows hosts\r\n127.0.0.1 localhost\r\n");
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void BeginApplyClearFinish_PreservesUnrelatedContentAndCrlf()
    {
        int flushes = 0;
        var mgr = new HostsManager(_hostsPath, _ => flushes++);

        var token = mgr.Begin();
        Assert.Equal(token, HostsManager.ReadSessionToken(_hostsPath));

        var pins = new Dictionary<string, string>
        {
            ["daily-cloudcode-pa.googleapis.com"] = "185.4.64.180",
            ["generativelanguage.googleapis.com"] = "185.4.64.180",
        };
        mgr.Apply(token, pins);

        var text = File.ReadAllText(_hostsPath);
        Assert.Contains("127.0.0.1 localhost\r\n", text);
        Assert.Contains("185.4.64.180 daily-cloudcode-pa.googleapis.com\r\n", text);
        Assert.True(File.Exists(mgr.BackupPath));
        Assert.Equal(1, flushes);

        mgr.Finish(token);
        var finalText = File.ReadAllText(_hostsPath);
        Assert.Equal("# Windows hosts\r\n127.0.0.1 localhost\r\n", finalText);
        Assert.Equal(string.Empty, HostsManager.ReadSessionToken(_hostsPath));
    }

    [Fact]
    public void Recover_CancelsActiveSession_AndOldTokenFailsWithExitCode2()
    {
        var mgr = new HostsManager(_hostsPath, _ => { });
        var token = mgr.Begin();
        mgr.Apply(token, new Dictionary<string, string> { ["daily-cloudcode-pa.googleapis.com"] = "185.4.64.180" });

        mgr.Recover();
        Assert.Empty(HostsManager.ReadManagedPins(_hostsPath));

        var ex = Assert.Throws<HostsHelperException>(() =>
            mgr.Apply(token, new Dictionary<string, string> { ["daily-cloudcode-pa.googleapis.com"] = "185.4.64.180" }));
        Assert.Equal(2, ex.ExitCode);
    }

    [Fact]
    public void Apply_RejectsDisallowedDomainOrPrivateIp()
    {
        var mgr = new HostsManager(_hostsPath, _ => { });
        var token = mgr.Begin();

        Assert.Throws<HostsHelperException>(() =>
            mgr.Apply(token, new Dictionary<string, string> { ["evil.example.com"] = "185.4.64.180" }));
        Assert.Throws<HostsHelperException>(() =>
            mgr.Apply(token, new Dictionary<string, string> { ["daily-cloudcode-pa.googleapis.com"] = "192.168.1.1" }));
    }

    [Fact]
    public void SplitHosts_RejectsMalformedOrDuplicateBlocks()
    {
        var duplicate = "# AG_UNLOCKER_HOSTS_BEGIN\n185.4.64.180 daily-cloudcode-pa.googleapis.com\n# AG_UNLOCKER_HOSTS_END\n# AG_UNLOCKER_HOSTS_BEGIN\n";
        Assert.Throws<HostsHelperException>(() => HostsManager.SplitHosts(System.Text.Encoding.UTF8.GetBytes(duplicate), strict: true));

        var unclosed = "# AG_UNLOCKER_HOSTS_BEGIN\n185.4.64.180 daily-cloudcode-pa.googleapis.com\n";
        Assert.Throws<HostsHelperException>(() => HostsManager.SplitHosts(System.Text.Encoding.UTF8.GetBytes(unclosed), strict: true));
    }
}
