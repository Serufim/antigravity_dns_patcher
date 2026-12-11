using System.ServiceProcess;
using System.Text;
using System.Text.Json;
using AGUnlock.Core;

namespace AGUnlock.HostsHelper;

internal static class Program
{
    private static int Main(string[] args)
    {
        string? hostsOverride = null;
        string? resultFile = null;
        string? userSid = null;
        bool isServiceMode = false;
        var positional = new List<string>();

        for (int i = 0; i < args.Length; i++)
        {
            var arg = args[i];
            if (arg == "--hosts" && i + 1 < args.Length)
            {
                hostsOverride = args[++i];
            }
            else if (arg == "--result-file" && i + 1 < args.Length)
            {
                resultFile = args[++i];
            }
            else if (arg == "--user-sid" && i + 1 < args.Length)
            {
                userSid = args[++i];
            }
            else if (arg == "--service")
            {
                isServiceMode = true;
            }
            else
            {
                positional.Add(arg);
            }
        }

        if (isServiceMode)
        {
            if (string.IsNullOrWhiteSpace(userSid))
            {
                Console.Error.WriteLine("--service требует --user-sid <SID>");
                return 1;
            }
            ServiceBase.Run(new HostsWindowsService(userSid));
            return 0;
        }

        HostsIpcResponse response;
        if (positional.Count >= 1 && positional[0] == "install-service")
        {
            var sid = positional.Count >= 2 ? positional[1] : (userSid ?? string.Empty);
            response = ExecuteAction(() =>
            {
                ServiceInstaller.InstallService(sid);
                return Constants.ExpectedHelperVersion;
            });
        }
        else if (positional.Count >= 1 && positional[0] == "uninstall-service")
        {
            response = ExecuteAction(() =>
            {
                ServiceInstaller.UninstallService();
                return "ok";
            });
        }
        else
        {
            response = HostsCommandDispatcher.Execute([.. positional], hostsOverride);
        }

        if (!string.IsNullOrWhiteSpace(resultFile))
        {
            try
            {
                var json = JsonSerializer.SerializeToUtf8Bytes(response);
                var tmp = resultFile + ".tmp-" + Guid.NewGuid().ToString("N");
                File.WriteAllBytes(tmp, json);
                File.Move(tmp, resultFile, overwrite: true);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine(ex.Message);
                return 1;
            }
        }

        if (!string.IsNullOrEmpty(response.Stdout))
        {
            Console.WriteLine(response.Stdout);
        }
        if (!string.IsNullOrEmpty(response.Stderr))
        {
            Console.Error.WriteLine(response.Stderr);
        }
        return response.ExitCode;
    }

    private static HostsIpcResponse ExecuteAction(Func<string> action)
    {
        try
        {
            var stdout = action();
            return new HostsIpcResponse(0, stdout, string.Empty);
        }
        catch (Exception ex)
        {
            return new HostsIpcResponse(1, string.Empty, ex.Message);
        }
    }
}
