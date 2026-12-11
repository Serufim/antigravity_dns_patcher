using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Text.Json;
using AGUnlock.Core;

namespace AGUnlock.HostsHelper;

internal sealed class HostsWindowsService : ServiceBase
{
    private readonly SecurityIdentifier _allowedUserSid;
    private CancellationTokenSource? _cts;
    private Task? _serverTask;

    public HostsWindowsService(string userSid)
    {
        ServiceName = Constants.ServiceName;
        _allowedUserSid = new SecurityIdentifier(userSid);
    }

    protected override void OnStart(string[] args)
    {
        _cts = new CancellationTokenSource();
        _serverTask = Task.Run(() => RunPipeLoopAsync(_cts.Token));
    }

    protected override void OnStop()
    {
        _cts?.Cancel();
        try { _serverTask?.Wait(TimeSpan.FromSeconds(3)); } catch { }
    }

    private async Task RunPipeLoopAsync(CancellationToken ct)
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
            PipeAccessRights.FullControl,
            AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null),
            PipeAccessRights.FullControl,
            AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            _allowedUserSid,
            PipeAccessRights.ReadWrite,
            AccessControlType.Allow));

        while (!ct.IsCancellationRequested)
        {
            NamedPipeServerStream? server = null;
            try
            {
                server = NamedPipeServerStreamAcl.Create(
                    Constants.PipeName,
                    PipeDirection.InOut,
                    NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous,
                    inBufferSize: 4096,
                    outBufferSize: 4096,
                    security);

                await server.WaitForConnectionAsync(ct).ConfigureAwait(false);
                await HandleClientAsync(server, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                await Task.Delay(100, ct).ConfigureAwait(false);
            }
            finally
            {
                server?.Dispose();
            }
        }
    }

    private static async Task HandleClientAsync(NamedPipeServerStream pipe, CancellationToken ct)
    {
        using var reader = new StreamReader(pipe, Encoding.UTF8, leaveOpen: true);
        await using var writer = new StreamWriter(pipe, Encoding.UTF8, leaveOpen: true) { AutoFlush = true };

        var line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
        HostsIpcResponse response;
        if (string.IsNullOrWhiteSpace(line))
        {
            response = new HostsIpcResponse(1, string.Empty, "Пустой IPC-запрос");
        }
        else
        {
            try
            {
                var req = JsonSerializer.Deserialize<HostsIpcRequest>(line);
                if (req?.Args == null)
                {
                    response = new HostsIpcResponse(1, string.Empty, "Неверный формат IPC-запроса");
                }
                else
                {
                    // IPC never accepts --hosts overrides; only system hosts is managed.
                    response = HostsCommandDispatcher.Execute(req.Args, hostsPathOverride: null);
                }
            }
            catch (Exception ex)
            {
                response = new HostsIpcResponse(1, string.Empty, ex.Message);
            }
        }

        var json = JsonSerializer.Serialize(response);
        await writer.WriteLineAsync(json).ConfigureAwait(false);
    }
}
