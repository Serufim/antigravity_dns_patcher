using System.Text.Json.Serialization;

namespace AGUnlock.Core;

public sealed record HostsIpcRequest(
    [property: JsonPropertyName("args")] string[] Args);

public sealed record HostsIpcResponse(
    [property: JsonPropertyName("exitCode")] int ExitCode,
    [property: JsonPropertyName("stdout")] string Stdout,
    [property: JsonPropertyName("stderr")] string Stderr);

public static class HostsCommandDispatcher
{
    public static HostsIpcResponse Execute(string[] args, string? hostsPathOverride = null, Action<string>? flushDns = null)
    {
        if (args.Length == 0)
        {
            return new HostsIpcResponse(1, string.Empty, "Использование: --version | begin | apply <token> <domain=ip...> | clear <token> | finish <token> | recover");
        }

        try
        {
            var cmd = args[0];
            if (cmd == "--version")
            {
                return new HostsIpcResponse(0, Constants.ExpectedHelperVersion, string.Empty);
            }

            var mgr = new HostsManager(hostsPathOverride, flushDns);
            switch (cmd)
            {
                case "begin":
                {
                    var token = mgr.Begin();
                    return new HostsIpcResponse(0, token, string.Empty);
                }
                case "apply":
                {
                    if (args.Length < 3)
                    {
                        return new HostsIpcResponse(1, string.Empty, "Использование: apply <token> <domain=ip...>");
                    }
                    var token = args[1];
                    var pins = new Dictionary<string, string>(StringComparer.Ordinal);
                    for (int i = 2; i < args.Length; i++)
                    {
                        var eq = args[i].IndexOf('=', StringComparison.Ordinal);
                        if (eq <= 0 || eq == args[i].Length - 1)
                        {
                            return new HostsIpcResponse(1, string.Empty, $"Неверная пара: {args[i]}");
                        }
                        var domain = args[i][..eq];
                        var ip = args[i][(eq + 1)..];
                        if (!Constants.AllowedHostsDomains.Contains(domain) || !DnsWire.IsPublicIPv4(ip))
                        {
                            return new HostsIpcResponse(1, string.Empty, $"Недопустимая запись: {args[i]}");
                        }
                        pins[domain] = ip;
                    }
                    mgr.Apply(token, pins);
                    return new HostsIpcResponse(0, string.Empty, string.Empty);
                }
                case "clear":
                {
                    if (args.Length != 2)
                    {
                        return new HostsIpcResponse(1, string.Empty, "Использование: clear <token>");
                    }
                    mgr.Clear(args[1]);
                    return new HostsIpcResponse(0, string.Empty, string.Empty);
                }
                case "finish":
                {
                    if (args.Length != 2)
                    {
                        return new HostsIpcResponse(1, string.Empty, "Использование: finish <token>");
                    }
                    mgr.Finish(args[1]);
                    return new HostsIpcResponse(0, string.Empty, string.Empty);
                }
                case "recover":
                {
                    mgr.Recover();
                    return new HostsIpcResponse(0, string.Empty, string.Empty);
                }
                default:
                    return new HostsIpcResponse(1, string.Empty, $"Неизвестная команда: {cmd}");
            }
        }
        catch (HostsHelperException ex)
        {
            return new HostsIpcResponse(ex.ExitCode, string.Empty, ex.Message);
        }
        catch (Exception ex)
        {
            return new HostsIpcResponse(1, string.Empty, ex.Message);
        }
    }
}
