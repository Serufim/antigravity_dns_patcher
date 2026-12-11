using System.Text.Json;
using AGUnlock.Core;
using Xunit;

namespace AGUnlock.Tests;

public class HostsProtocolTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"ag-proto-{Guid.NewGuid():N}");
    private readonly string _hostsPath;

    public HostsProtocolTests()
    {
        Directory.CreateDirectory(_tempDir);
        _hostsPath = Path.Combine(_tempDir, "hosts");
        File.WriteAllText(_hostsPath, "127.0.0.1 localhost\n");
    }

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void Dispatcher_RoundTripAndIpcJsonSerialization()
    {
        var ver = HostsCommandDispatcher.Execute(["--version"]);
        Assert.Equal(0, ver.ExitCode);
        Assert.Equal(Constants.ExpectedHelperVersion, ver.Stdout);

        var begin = HostsCommandDispatcher.Execute(["begin"], _hostsPath, _ => { });
        Assert.Equal(0, begin.ExitCode);
        var token = begin.Stdout;

        var apply = HostsCommandDispatcher.Execute(["apply", token, "daily-cloudcode-pa.googleapis.com=185.4.64.180"], _hostsPath, _ => { });
        Assert.Equal(0, apply.ExitCode);

        var req = new HostsIpcRequest(["finish", token]);
        var reqJson = JsonSerializer.Serialize(req);
        var parsedReq = JsonSerializer.Deserialize<HostsIpcRequest>(reqJson)!;
        var finish = HostsCommandDispatcher.Execute(parsedReq.Args, _hostsPath, _ => { });
        Assert.Equal(0, finish.ExitCode);
        Assert.Empty(HostsManager.ReadManagedPins(_hostsPath));
    }

    [Fact]
    public void Dispatcher_RejectsInvalidDomain()
    {
        var begin = HostsCommandDispatcher.Execute(["begin"], _hostsPath, _ => { });
        var bad = HostsCommandDispatcher.Execute(["apply", begin.Stdout, "bad.example.com=185.4.64.180"], _hostsPath, _ => { });
        Assert.Equal(1, bad.ExitCode);
    }
}
