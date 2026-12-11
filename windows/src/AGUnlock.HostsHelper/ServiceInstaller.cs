using System.Diagnostics;
using System.Security.Principal;
using AGUnlock.Core;

namespace AGUnlock.HostsHelper;

internal static class ServiceInstaller
{
    public static string InstalledDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "AG unlock");

    public static string InstalledExecutablePath =>
        Path.Combine(InstalledDirectory, "AGUnlock.HostsHelper.exe");

    public static void InstallService(string userSid)
    {
        if (string.IsNullOrWhiteSpace(userSid))
        {
            throw new HostsHelperException("Не указан SID пользователя для службы");
        }
        var sid = new SecurityIdentifier(userSid);
        var currentExe = Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(currentExe) || !File.Exists(currentExe))
        {
            throw new HostsHelperException("Не удалось определить путь к AGUnlock.HostsHelper.exe");
        }

        RunSc("stop", Constants.ServiceName, ignoreFailure: true);
        WaitForServiceStopped(Constants.ServiceName, TimeSpan.FromSeconds(5));
        RunSc("delete", Constants.ServiceName, ignoreFailure: true);
        Thread.Sleep(300);

        Directory.CreateDirectory(InstalledDirectory);
        File.Copy(currentExe, InstalledExecutablePath, overwrite: true);

        var binPath = $"\"{InstalledExecutablePath}\" --service --user-sid {sid.Value}";
        var createArgs = $"create {Constants.ServiceName} binPath= \"{binPath.Replace("\"", "\\\"")}\" start= auto DisplayName= \"AG unlock Hosts Helper\"";
        RunScRaw(createArgs, ignoreFailure: false);
        RunScRaw($"description {Constants.ServiceName} \"Узкий помощник для временных DNS-пинов AG unlock в файле hosts.\"", ignoreFailure: true);
        RunSc("start", Constants.ServiceName, ignoreFailure: false);
    }

    public static void UninstallService()
    {
        RunSc("stop", Constants.ServiceName, ignoreFailure: true);
        WaitForServiceStopped(Constants.ServiceName, TimeSpan.FromSeconds(5));
        RunSc("delete", Constants.ServiceName, ignoreFailure: true);
        Thread.Sleep(300);

        try
        {
            if (File.Exists(InstalledExecutablePath))
            {
                File.Delete(InstalledExecutablePath);
            }
            if (Directory.Exists(InstalledDirectory) && !Directory.EnumerateFileSystemEntries(InstalledDirectory).Any())
            {
                Directory.Delete(InstalledDirectory);
            }
        }
        catch (Exception ex)
        {
            throw new HostsHelperException($"Служба удалена, но файл не удалось удалить: {ex.Message}");
        }
    }

    private static void WaitForServiceStopped(string serviceName, TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        while (DateTime.UtcNow < deadline)
        {
            var (code, stdout, _) = RunScCapture($"query {serviceName}");
            if (code != 0 || stdout.Contains("STOPPED", StringComparison.OrdinalIgnoreCase))
            {
                return;
            }
            Thread.Sleep(200);
        }
    }

    private static void RunSc(string verb, string serviceName, bool ignoreFailure)
        => RunScRaw($"{verb} {serviceName}", ignoreFailure);

    private static void RunScRaw(string arguments, bool ignoreFailure)
    {
        var (code, stdout, stderr) = RunScCapture(arguments);
        if (code != 0 && !ignoreFailure)
        {
            var msg = string.IsNullOrWhiteSpace(stderr) ? stdout : stderr;
            throw new HostsHelperException($"sc.exe ({arguments}): {msg.Trim()}");
        }
    }

    private static (int ExitCode, string Stdout, string Stderr) RunScCapture(string arguments)
    {
        using var proc = Process.Start(new ProcessStartInfo
        {
            FileName = "sc.exe",
            Arguments = arguments,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        }) ?? throw new HostsHelperException("Не удалось запустить sc.exe");

        var stdout = proc.StandardOutput.ReadToEnd();
        var stderr = proc.StandardError.ReadToEnd();
        proc.WaitForExit(10000);
        return (proc.ExitCode, stdout, stderr);
    }
}
