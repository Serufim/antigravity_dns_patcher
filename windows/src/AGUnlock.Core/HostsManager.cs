using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace AGUnlock.Core;

public sealed class HostsHelperException : Exception
{
    public int ExitCode { get; }

    public HostsHelperException(string message, int exitCode = 1) : base(message)
    {
        ExitCode = exitCode;
    }
}

public sealed class HostsManager
{
    public const string BeginMarker = "# AG_UNLOCKER_HOSTS_BEGIN";
    public const string EndMarker = "# AG_UNLOCKER_HOSTS_END";

    public string HostsPath { get; }
    public string LockPath => HostsPath + ".ag-v3.lock";
    public string SessionPath => HostsPath + ".ag-v3.session";
    public string BackupPath => HostsPath + ".ag-v3.backup";

    private readonly Action<string> _flushDns;

    public HostsManager(string? hostsPath = null, Action<string>? flushDns = null)
    {
        HostsPath = Path.GetFullPath(string.IsNullOrWhiteSpace(hostsPath) ? DefaultSystemHostsPath() : hostsPath);
        _flushDns = flushDns ?? DefaultFlushDns;
    }

    public static string DefaultSystemHostsPath()
    {
        var sysRoot = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        if (string.IsNullOrWhiteSpace(sysRoot))
        {
            sysRoot = Environment.GetEnvironmentVariable("SystemRoot") ?? @"C:\Windows";
        }
        return Path.Combine(sysRoot, "System32", "drivers", "etc", "hosts");
    }

    public static void EnsureNotReparsePoint(string path, bool mustExist)
    {
        if (!File.Exists(path) && !Directory.Exists(path))
        {
            if (mustExist)
            {
                throw new HostsHelperException($"Файл {path} не найден");
            }
            return;
        }

        var attrs = File.GetAttributes(path);
        if ((attrs & FileAttributes.ReparsePoint) != 0)
        {
            throw new HostsHelperException($"Отказ: {path} является symlink/reparse point");
        }
        if ((attrs & FileAttributes.Directory) != 0)
        {
            throw new HostsHelperException($"Отказ: {path} должен быть обычным файлом");
        }
    }

    public static (byte[] Outside, Dictionary<string, string> Pins) SplitHosts(byte[] data, bool strict)
    {
        var text = Encoding.UTF8.GetString(data);
        var outside = new StringBuilder();
        var pins = new Dictionary<string, string>(StringComparer.Ordinal);
        bool inside = false;
        bool seen = false;

        int i = 0;
        while (i < text.Length)
        {
            int lineEnd = i;
            while (lineEnd < text.Length && text[lineEnd] != '\n' && text[lineEnd] != '\r')
            {
                lineEnd++;
            }

            int nextStart = lineEnd;
            if (lineEnd < text.Length)
            {
                if (text[lineEnd] == '\r' && lineEnd + 1 < text.Length && text[lineEnd + 1] == '\n')
                {
                    nextStart = lineEnd + 2;
                }
                else
                {
                    nextStart = lineEnd + 1;
                }
            }

            var lineWithoutEnding = text[i..lineEnd];
            var lineWithEnding = text[i..nextStart];

            if (lineWithoutEnding == BeginMarker)
            {
                if (inside || seen)
                {
                    throw new HostsHelperException("Повторный hosts-блок; требуется ручная проверка");
                }
                inside = true;
                seen = true;
            }
            else if (lineWithoutEnding == EndMarker)
            {
                if (!inside)
                {
                    throw new HostsHelperException("Неожиданный конец hosts-блока");
                }
                inside = false;
            }
            else if (inside)
            {
                if (strict)
                {
                    var parts = lineWithoutEnding.Split([' ', '\t'], StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length != 2)
                    {
                        throw new HostsHelperException("Некорректная запись управляемого hosts-блока");
                    }
                    var ip = parts[0];
                    var domain = parts[1];
                    if (!Constants.AllowedHostsDomains.Contains(domain) || !DnsWire.IsPublicIPv4(ip) || pins.ContainsKey(domain))
                    {
                        throw new HostsHelperException("Некорректная запись управляемого hosts-блока");
                    }
                    pins[domain] = ip;
                }
            }
            else
            {
                outside.Append(lineWithEnding);
            }

            i = nextStart;
        }

        if (inside)
        {
            throw new HostsHelperException("Незакрытый hosts-блок");
        }

        return (Encoding.UTF8.GetBytes(outside.ToString()), pins);
    }

    public static byte[] RenderHosts(byte[] data, IReadOnlyDictionary<string, string> pins)
    {
        var (outside, _) = SplitHosts(data, strict: pins.Count > 0);
        if (pins.Count == 0)
        {
            return outside;
        }

        foreach (var (domain, ip) in pins)
        {
            if (!Constants.AllowedHostsDomains.Contains(domain) || !DnsWire.IsPublicIPv4(ip))
            {
                throw new HostsHelperException("Неверный DNS-план");
            }
        }

        var outsideStr = Encoding.UTF8.GetString(outside);
        var eol = outsideStr.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
        var sb = new StringBuilder(outsideStr);
        if (sb.Length > 0 && sb[^1] != '\n' && sb[^1] != '\r')
        {
            sb.Append(eol);
        }

        sb.Append(BeginMarker).Append(eol);
        foreach (var domain in pins.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            sb.Append(pins[domain]).Append(' ').Append(domain).Append(eol);
        }
        sb.Append(EndMarker).Append(eol);

        return Encoding.UTF8.GetBytes(sb.ToString());
    }

    public static Dictionary<string, string> ReadManagedPins(string? hostsPath = null)
    {
        var path = Path.GetFullPath(string.IsNullOrWhiteSpace(hostsPath) ? DefaultSystemHostsPath() : hostsPath);
        if (!File.Exists(path))
        {
            return new Dictionary<string, string>(StringComparer.Ordinal);
        }

        try
        {
            EnsureNotReparsePoint(path, mustExist: true);
            var bytes = ReadAllBytesShared(path);
            var (_, pins) = SplitHosts(bytes, strict: true);
            return pins;
        }
        catch
        {
            return new Dictionary<string, string>(StringComparer.Ordinal);
        }
    }

    public static string ReadSessionToken(string? hostsPath = null)
    {
        var path = Path.GetFullPath(string.IsNullOrWhiteSpace(hostsPath) ? DefaultSystemHostsPath() : hostsPath) + ".ag-v3.session";
        if (!File.Exists(path))
        {
            return string.Empty;
        }
        try
        {
            EnsureNotReparsePoint(path, mustExist: true);
            return Encoding.UTF8.GetString(ReadAllBytesShared(path)).Trim();
        }
        catch
        {
            return string.Empty;
        }
    }

    private static byte[] ReadAllBytesShared(string path)
    {
        for (int attempt = 0; attempt < 3; attempt++)
        {
            try
            {
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var ms = new MemoryStream();
                fs.CopyTo(ms);
                return ms.ToArray();
            }
            catch (IOException) when (attempt < 2)
            {
                Thread.Sleep(30);
            }
        }
        using var finalFs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var finalMs = new MemoryStream();
        finalFs.CopyTo(finalMs);
        return finalMs.ToArray();
    }

    private T WithLock<T>(Func<T> action)
    {
        EnsureNotReparsePoint(LockPath, mustExist: false);
        var dir = Path.GetDirectoryName(LockPath)!;
        Directory.CreateDirectory(dir);

        var deadline = DateTime.UtcNow.AddSeconds(3);
        while (true)
        {
            try
            {
                using var fs = new FileStream(LockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
                return action();
            }
            catch (IOException)
            {
                if (DateTime.UtcNow >= deadline)
                {
                    throw new HostsHelperException("Другой процесс уже выполняет эту операцию");
                }
                Thread.Sleep(50);
            }
        }
    }

    private string ReadToken()
    {
        EnsureNotReparsePoint(SessionPath, mustExist: false);
        if (!File.Exists(SessionPath))
        {
            return string.Empty;
        }
        return File.ReadAllText(SessionPath, Encoding.UTF8).Trim();
    }

    private void WriteSession(string token)
    {
        EnsureNotReparsePoint(SessionPath, mustExist: false);
        AtomicWrite(SessionPath, Encoding.UTF8.GetBytes(token));
    }

    private void WritePins(IReadOnlyDictionary<string, string> pins)
    {
        EnsureNotReparsePoint(HostsPath, mustExist: true);
        var original = File.ReadAllBytes(HostsPath);
        var changed = RenderHosts(original, pins);
        if (changed.AsSpan().SequenceEqual(original))
        {
            return;
        }

        EnsureNotReparsePoint(BackupPath, mustExist: false);
        var currentCheck = File.ReadAllBytes(HostsPath);
        if (!currentCheck.AsSpan().SequenceEqual(original))
        {
            throw new HostsHelperException("Hosts изменился другим процессом");
        }

        AtomicWrite(BackupPath, original);
        AtomicWrite(HostsPath, changed);
        _flushDns(HostsPath);
    }

    private static void AtomicWrite(string path, byte[] data)
    {
        var dir = Path.GetDirectoryName(path)!;
        var tmp = Path.Combine(dir, $".{Path.GetFileName(path)}.tmp-{Guid.NewGuid():N}");
        try
        {
            File.WriteAllBytes(tmp, data);

            for (int attempt = 0; attempt < 5; attempt++)
            {
                try
                {
                    if (File.Exists(path))
                    {
                        File.Replace(tmp, path, destinationBackupFileName: null, ignoreMetadataErrors: true);
                    }
                    else
                    {
                        File.Move(tmp, path, overwrite: true);
                    }
                    return;
                }
                catch (IOException) when (attempt < 4)
                {
                    Thread.Sleep(80);
                }
            }

            throw new HostsHelperException($"Не удалось атомарно обновить {path}");
        }
        finally
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
        }
    }

    private static void ValidateTokenSyntax(string token)
    {
        if (string.IsNullOrWhiteSpace(token) || !Guid.TryParse(token, out _))
        {
            throw new HostsHelperException("Неверный формат токена сеанса");
        }
    }

    public string Begin()
    {
        return WithLock(() =>
        {
            var token = Guid.NewGuid().ToString("D").ToLowerInvariant();
            WriteSession(token);
            WritePins(new Dictionary<string, string>());
            return token;
        });
    }

    public void Apply(string token, IReadOnlyDictionary<string, string> pins)
    {
        ValidateTokenSyntax(token);
        WithLock(() =>
        {
            if (ReadToken() != token)
            {
                throw new HostsHelperException("Сеанс остановлен командой recover", exitCode: 2);
            }
            WritePins(pins);
            return 0;
        });
    }

    public void Clear(string token)
    {
        ValidateTokenSyntax(token);
        WithLock(() =>
        {
            if (ReadToken() != token)
            {
                throw new HostsHelperException("Сеанс остановлен командой recover", exitCode: 2);
            }
            WritePins(new Dictionary<string, string>());
            return 0;
        });
    }

    public void Finish(string token)
    {
        ValidateTokenSyntax(token);
        WithLock(() =>
        {
            if (ReadToken() == token)
            {
                WritePins(new Dictionary<string, string>());
                WriteSession(string.Empty);
            }
            return 0;
        });
    }

    public void Recover()
    {
        WithLock(() =>
        {
            WriteSession(string.Empty);
            WritePins(new Dictionary<string, string>());
            return 0;
        });
    }

    private static void DefaultFlushDns(string hostsPath)
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }
        if (!string.Equals(Path.GetFullPath(hostsPath), Path.GetFullPath(DefaultSystemHostsPath()), StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        try
        {
            FlushTargetedDnsEntries();
        }
        catch
        {
            // Best-effort targeted flush
        }

        try
        {
            if (DnsFlushResolverCache())
            {
                return;
            }
        }
        catch
        {
            // Fall back to ipconfig /flushdns
        }

        try
        {
            using var proc = Process.Start(new ProcessStartInfo
            {
                FileName = "ipconfig.exe",
                Arguments = "/flushdns",
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            });
            proc?.WaitForExit(5000);
        }
        catch
        {
            // Best-effort DNS cache flush
        }
    }

    [DllImport("dnsapi.dll", EntryPoint = "DnsFlushResolverCache")]
    private static extern bool DnsFlushResolverCache();

    [UnmanagedFunctionPointer(CallingConvention.Winapi, CharSet = CharSet.Unicode)]
    private delegate int DnsFlushResolverCacheEntryWDelegate(string hostName);

    private static void FlushTargetedDnsEntries()
    {
        if (!NativeLibrary.TryLoad("dnsapi.dll", out var lib))
        {
            return;
        }
        try
        {
            if (!NativeLibrary.TryGetExport(lib, "DnsFlushResolverCacheEntry_W", out var proc))
            {
                return;
            }
            var flushEntry = Marshal.GetDelegateForFunctionPointer<DnsFlushResolverCacheEntryWDelegate>(proc);
            foreach (var domain in Constants.AllowedHostsDomains)
            {
                flushEntry(domain);
            }
        }
        finally
        {
            NativeLibrary.Free(lib);
        }
    }
}
