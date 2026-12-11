using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using AGUnlock.Core;

namespace AGUnlock.App;

public static class HostsClient
{
    public static string? FindBundledHelperPath()
    {
        var baseDir = AppContext.BaseDirectory;
        var beside = Path.Combine(baseDir, "AGUnlock.HostsHelper.exe");
        if (File.Exists(beside))
        {
            return beside;
        }
        return null;
    }

    public static string InstalledHelperPath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "AG unlock", "AGUnlock.HostsHelper.exe");

    public static string CurrentUserSid()
        => WindowsIdentity.GetCurrent().User?.Value ?? string.Empty;

    public static string GetManualInstallCommand()
    {
        var helper = FindBundledHelperPath() ?? "AGUnlock.HostsHelper.exe";
        var sid = CurrentUserSid();
        return $"\"{helper}\" install-service {sid}";
    }

    public static async Task<HelperStatus> GetHelperStatusAsync(CancellationToken ct = default)
    {
        bool bundled = FindBundledHelperPath() != null;
        bool installed = File.Exists(InstalledHelperPath);
        if (!installed)
        {
            return new HelperStatus(false, false, bundled, string.Empty);
        }

        try
        {
            var resp = await RunViaPipeAsync(["--version"], TimeSpan.FromSeconds(2), ct).ConfigureAwait(false);
            if (resp.ExitCode == 0)
            {
                var ver = resp.Stdout.Trim();
                return new HelperStatus(true, ver == Constants.ExpectedHelperVersion, bundled, ver);
            }
        }
        catch
        {
            // Service not running or pipe unreachable
        }

        return new HelperStatus(true, false, bundled, string.Empty);
    }

    public static async Task<string> RunHelperAsync(string[] args, bool useService, CancellationToken ct = default)
    {
        if (useService)
        {
            var resp = await RunViaPipeAsync(args, TimeSpan.FromSeconds(15), ct).ConfigureAwait(false);
            if (resp.ExitCode == 2)
            {
                throw new EngineCancelledException(string.IsNullOrWhiteSpace(resp.Stderr) ? "Сеанс остановлен командой recover" : resp.Stderr.Trim());
            }
            if (resp.ExitCode != 0)
            {
                throw new EngineException(string.IsNullOrWhiteSpace(resp.Stderr) ? $"helper: exit {resp.ExitCode}" : resp.Stderr.Trim());
            }
            return resp.Stdout.Trim();
        }

        return await RunElevatedHelperAsync(args, ct).ConfigureAwait(false);
    }

    public static async Task<HelperStatus> InstallServiceAsync(CancellationToken ct = default)
    {
        var sid = CurrentUserSid();
        if (string.IsNullOrWhiteSpace(sid))
        {
            throw new EngineException("Не удалось определить SID текущего пользователя Windows");
        }
        _ = await RunElevatedHelperAsync(["install-service", sid], ct).ConfigureAwait(false);
        return await GetHelperStatusAsync(ct).ConfigureAwait(false);
    }

    public static async Task<HelperStatus> UninstallServiceAsync(CancellationToken ct = default)
    {
        _ = await RunElevatedHelperAsync(["uninstall-service"], ct).ConfigureAwait(false);
        return await GetHelperStatusAsync(ct).ConfigureAwait(false);
    }

    private static async Task<HostsIpcResponse> RunViaPipeAsync(string[] args, TimeSpan timeout, CancellationToken ct)
    {
        using var pipe = new NamedPipeClientStream(".", Constants.PipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(timeout);

        await pipe.ConnectAsync(timeoutCts.Token).ConfigureAwait(false);
        using var reader = new StreamReader(pipe, Encoding.UTF8, leaveOpen: true);
        await using var writer = new StreamWriter(pipe, Encoding.UTF8, leaveOpen: true) { AutoFlush = true };

        var reqJson = JsonSerializer.Serialize(new HostsIpcRequest(args));
        await writer.WriteLineAsync(reqJson.AsMemory(), timeoutCts.Token).ConfigureAwait(false);
        var line = await reader.ReadLineAsync(timeoutCts.Token).ConfigureAwait(false);
        if (string.IsNullOrWhiteSpace(line))
        {
            throw new EngineException("Пустой ответ службы AGUnlockHostsService");
        }
        return JsonSerializer.Deserialize<HostsIpcResponse>(line)
            ?? throw new EngineException("Неверный ответ службы AGUnlockHostsService");
    }

    private static async Task<string> RunElevatedHelperAsync(string[] args, CancellationToken ct)
    {
        var helperPath = FindBundledHelperPath()
            ?? throw new EngineException("Не найден встроенный бинарник AGUnlock.HostsHelper.exe");

        var resultFile = Path.Combine(Path.GetTempPath(), $"ag-unlock-res-{Guid.NewGuid():N}.json");
        try
        {
            var fullArgs = args.Concat(["--result-file", resultFile]).Select(QuoteArg);
            var psi = new ProcessStartInfo
            {
                FileName = helperPath,
                Arguments = string.Join(' ', fullArgs),
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            };

            Process proc;
            try
            {
                proc = Process.Start(psi) ?? throw new EngineException("Не удалось запустить помощник");
            }
            catch (System.ComponentModel.Win32Exception ex) when (ex.NativeErrorCode == 1223)
            {
                throw new EngineException("Операция отменена пользователем (UAC)");
            }

            using (proc)
            {
                await proc.WaitForExitAsync(ct).ConfigureAwait(false);
                if (File.Exists(resultFile))
                {
                    var json = await File.ReadAllTextAsync(resultFile, Encoding.UTF8, ct).ConfigureAwait(false);
                    var resp = JsonSerializer.Deserialize<HostsIpcResponse>(json);
                    if (resp != null)
                    {
                        if (resp.ExitCode == 2)
                        {
                            throw new EngineCancelledException(string.IsNullOrWhiteSpace(resp.Stderr) ? "Сеанс остановлен командой recover" : resp.Stderr.Trim());
                        }
                        if (resp.ExitCode != 0)
                        {
                            throw new EngineException(string.IsNullOrWhiteSpace(resp.Stderr) ? $"helper: exit {resp.ExitCode}" : resp.Stderr.Trim());
                        }
                        return resp.Stdout.Trim();
                    }
                }

                if (proc.ExitCode == 2)
                {
                    throw new EngineCancelledException("Сеанс остановлен командой recover");
                }
                if (proc.ExitCode != 0)
                {
                    throw new EngineException($"helper: exit {proc.ExitCode}");
                }
                return string.Empty;
            }
        }
        finally
        {
            try { if (File.Exists(resultFile)) File.Delete(resultFile); } catch { }
        }
    }

    private static string QuoteArg(string arg)
    {
        if (string.IsNullOrEmpty(arg))
        {
            return "\"\"";
        }
        if (!arg.Any(c => char.IsWhiteSpace(c) || c == '"'))
        {
            return arg;
        }
        return "\"" + arg.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";
    }
}
