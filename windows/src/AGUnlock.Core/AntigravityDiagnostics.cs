using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace AGUnlock.Core;

public static class AntigravityDiagnostics
{
    private static readonly byte[] OrigNeedle = Encoding.UTF8.GetBytes("ineligible");
    private static readonly byte[] PatchNeedle = Encoding.UTF8.GetBytes("inexigible");

    public static (int Original, int Patched) CountMarkers(string filePath)
    {
        using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        const int chunkSize = 1024 * 1024;
        var buffer = new byte[chunkSize];
        byte[] tail = [];
        int origCount = 0;
        int patchCount = 0;

        while (true)
        {
            int read = fs.Read(buffer, 0, chunkSize);
            if (read == 0)
            {
                break;
            }
            var window = new byte[tail.Length + read];
            Buffer.BlockCopy(tail, 0, window, 0, tail.Length);
            Buffer.BlockCopy(buffer, 0, window, tail.Length, read);

            origCount += CountOccurrences(window, OrigNeedle) - CountOccurrences(tail, OrigNeedle);
            patchCount += CountOccurrences(window, PatchNeedle) - CountOccurrences(tail, PatchNeedle);

            int tailLen = Math.Min(9, window.Length);
            tail = new byte[tailLen];
            Buffer.BlockCopy(window, window.Length - tailLen, tail, 0, tailLen);
        }

        return (origCount, patchCount);
    }

    private static int CountOccurrences(ReadOnlySpan<byte> data, ReadOnlySpan<byte> needle)
    {
        if (needle.IsEmpty || data.Length < needle.Length)
        {
            return 0;
        }
        int count = 0;
        int index = 0;
        while (index <= data.Length - needle.Length)
        {
            int pos = data[index..].IndexOf(needle);
            if (pos < 0)
            {
                break;
            }
            count++;
            index += pos + needle.Length;
        }
        return count;
    }

    public static string? FindAntigravityExecutable(IEnumerable<string>? customDirs = null)
    {
        foreach (var dir in customDirs ?? GetCandidateInstallDirs())
        {
            var exe = Path.Combine(dir, "Antigravity.exe");
            if (File.Exists(exe))
            {
                return exe;
            }
        }
        return null;
    }

    public static IEnumerable<string> GetCandidateInstallDirs()
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var programFilesX86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);

        if (!string.IsNullOrWhiteSpace(localAppData))
        {
            yield return Path.Combine(localAppData, "Programs", "Antigravity");
        }
        if (!string.IsNullOrWhiteSpace(programFiles))
        {
            yield return Path.Combine(programFiles, "Antigravity");
        }
        if (!string.IsNullOrWhiteSpace(programFilesX86))
        {
            yield return Path.Combine(programFilesX86, "Antigravity");
        }
    }

    public static string InspectInstallation(IEnumerable<string>? installDirs = null)
    {
        var lines = new List<string>();
        string[] relativeBins =
        [
            Path.Combine("resources", "bin", "language_server.exe"),
            Path.Combine("resources", "app", "extensions", "antigravity", "bin", "language_server_windows_x64.exe"),
            "language_server.exe",
        ];

        foreach (var dir in installDirs ?? GetCandidateInstallDirs())
        {
            var exe = Path.Combine(dir, "Antigravity.exe");
            if (!File.Exists(exe))
            {
                continue;
            }

            try
            {
                var verInfo = FileVersionInfo.GetVersionInfo(exe);
                var version = string.IsNullOrWhiteSpace(verInfo.ProductVersion) ? "неизвестная версия" : verInfo.ProductVersion;
                var bin = relativeBins.Select(rel => Path.Combine(dir, rel)).FirstOrDefault(File.Exists);
                if (bin == null)
                {
                    lines.Add($"Antigravity ({dir}): {version} — бинарник language_server не найден.");
                    continue;
                }

                var (original, patched) = CountMarkers(bin);
                string state = (patched > 0, original > 0) switch
                {
                    (true, false) => "есть маркеры прежнего патча",
                    (true, true) => "смешанные маркеры — состояние неизвестно",
                    (false, true) => "маркеров патча нет",
                    _ => "сигнатура неизвестна",
                };
                lines.Add($"Antigravity.exe: {version} — {state}.");
            }
            catch (Exception ex)
            {
                lines.Add($"Antigravity ({dir}): не удалось проверить ({ex.Message}).");
            }
        }

        if (lines.Count == 0)
        {
            lines.Add("Antigravity не найден в стандартных папках установки Windows.");
        }

        lines.AddRange([
            string.Empty,
            "Сетевая диагностика Windows:",
            $"Активный лог Antigravity: {RegionLogMonitor.DiscoverWindowsLogPath() ?? "не найден"}",
            FormatProxyEnvironment(),
            FormatActiveAdapters(),
            string.Empty,
            "Что делать:",
            "1. Включи DNS, дождись применённых пинов и открой Antigravity.",
            "2. Проверь новый запрос модели в приложении.",
            "User location is not supported — серверный региональный отказ: проверь другой DNS/выход.",
            "Ineligible при входе — повод отдельно исследовать клиентскую проверку. Одних маркеров в бинарнике недостаточно.",
            string.Empty,
            "Автопатч не выполняется. Файлы Antigravity и подпись не изменены.",
        ]);

        return string.Join(Environment.NewLine, lines);
    }

    public static string FormatProxyEnvironment(Func<string, string?>? getEnv = null)
    {
        getEnv ??= Environment.GetEnvironmentVariable;
        var found = new List<string>();
        foreach (var name in new[] { "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY" })
        {
            var val = getEnv(name) ?? getEnv(name.ToLowerInvariant());
            if (!string.IsNullOrWhiteSpace(val))
            {
                found.Add($"{name}={val}");
            }
        }
        return found.Count == 0
            ? "Системные переменные прокси (HTTP_PROXY/HTTPS_PROXY): не заданы"
            : "Системные переменные прокси: " + string.Join(", ", found);
    }

    private static string FormatActiveAdapters()
    {
        try
        {
            var nics = NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
                .Take(6)
                .ToList();
            if (nics.Count == 0)
            {
                return "Активные сетевые адаптеры: не найдены";
            }
            var items = new List<string>();
            foreach (var nic in nics)
            {
                string mtu = "?";
                try { mtu = nic.GetIPProperties().GetIPv4Properties().Mtu.ToString(); } catch { }
                bool hasGlobalV6 = false;
                try
                {
                    hasGlobalV6 = nic.GetIPProperties().UnicastAddresses.Any(a =>
                        a.Address.AddressFamily == AddressFamily.InterNetworkV6 &&
                        !a.Address.IsIPv6LinkLocal &&
                        !a.Address.IsIPv6SiteLocal);
                }
                catch { }
                items.Add($"{nic.Name} (MTU {mtu}, IPv6: {(hasGlobalV6 ? "да" : "нет")})");
            }
            return "Активные адаптеры: " + string.Join("; ", items);
        }
        catch (Exception ex)
        {
            return $"Активные адаптеры: не удалось определить ({ex.Message})";
        }
    }
}
