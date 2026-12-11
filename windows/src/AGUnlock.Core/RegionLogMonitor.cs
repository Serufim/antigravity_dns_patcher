using System.Text;

namespace AGUnlock.Core;

public readonly record struct LogPollResult(
    bool RegionBlocked,
    bool ProxyDropped,
    bool ModelOverloaded503,
    bool QuotaExhausted429,
    bool ModelAnswered);

public sealed class RegionLogMonitor
{
    private const int MaxTailReadBytes = 1048576;
    private const int MaxPendingBytes = 16384;
    private readonly Func<string?> _pathResolver;
    private string? _resolvedPath;
    private DateTime _createdUtc;
    private long _offset;
    private byte[] _pending = [];

    public string? CurrentPath => _resolvedPath ?? _pathResolver();

    public RegionLogMonitor(string? explicitPath = null)
    {
        _pathResolver = explicitPath != null
            ? () => explicitPath
            : DiscoverWindowsLogPath;
        Reset();
    }

    public static string? DiscoverWindowsLogPath()
        => DiscoverWindowsLogPath(null, null);

    public static string? DiscoverWindowsLogPath(IEnumerable<string>? profileRoots, string? userProfile)
    {
        var candidates = new List<string>();
        var roots = (profileRoots ?? [
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        ]).Where(r => !string.IsNullOrWhiteSpace(r)).Distinct(StringComparer.OrdinalIgnoreCase);

        foreach (var root in roots)
        {
            if (!Directory.Exists(root))
            {
                continue;
            }
            IEnumerable<string> productDirs;
            try
            {
                productDirs = Directory.EnumerateDirectories(root, "Antigravity*").Take(8);
            }
            catch
            {
                continue;
            }

            foreach (var productDir in productDirs)
            {
                var logsDir = Path.Combine(productDir, "logs");
                if (!Directory.Exists(logsDir))
                {
                    continue;
                }
                foreach (var pattern in new[] { "language_server*.log", "ls-main.log" })
                {
                    try
                    {
                        foreach (var file in Directory.EnumerateFiles(logsDir, pattern, SearchOption.AllDirectories))
                        {
                            candidates.Add(file);
                        }
                    }
                    catch
                    {
                        // Ignore inaccessible subdirectories
                    }
                }
            }
        }

        var home = string.IsNullOrWhiteSpace(userProfile)
            ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
            : userProfile;
        if (!string.IsNullOrWhiteSpace(home))
        {
            var cliLogs = Path.Combine(home, ".gemini", "antigravity-cli", "log");
            if (Directory.Exists(cliLogs))
            {
                try
                {
                    foreach (var file in Directory.EnumerateFiles(cliLogs, "cli-*.log", SearchOption.TopDirectoryOnly))
                    {
                        candidates.Add(file);
                    }
                }
                catch
                {
                    // Ignore inaccessible CLI log dir
                }
            }
        }

        return candidates
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Select(p => new FileInfo(p))
            .Where(fi => fi.Exists)
            .OrderByDescending(fi => fi.LastWriteTimeUtc)
            .FirstOrDefault()
            ?.FullName;
    }

    public void Reset()
    {
        _resolvedPath = _pathResolver();
        _pending = [];
        if (_resolvedPath != null && File.Exists(_resolvedPath))
        {
            try
            {
                var fi = new FileInfo(_resolvedPath);
                _createdUtc = fi.CreationTimeUtc;
                _offset = fi.Length;
                return;
            }
            catch
            {
                // Fall through
            }
        }

        _createdUtc = default;
        _offset = 0;
    }

    public bool Failed() => Poll().RegionBlocked;

    public LogPollResult Poll()
    {
        var latestPath = _pathResolver();
        if (string.IsNullOrEmpty(latestPath) || !File.Exists(latestPath))
        {
            return default;
        }

        try
        {
            using var fs = new FileStream(latestPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var fi = new FileInfo(latestPath);
            long fileSize = fs.Length;

            if (!string.Equals(_resolvedPath, latestPath, StringComparison.OrdinalIgnoreCase) ||
                _createdUtc != fi.CreationTimeUtc ||
                fileSize < _offset)
            {
                _resolvedPath = latestPath;
                _createdUtc = fi.CreationTimeUtc;
                _offset = 0;
                _pending = [];
            }

            if (fileSize > _offset && fileSize - _offset > MaxTailReadBytes)
            {
                _offset = fileSize - MaxTailReadBytes;
                _pending = [];
            }

            fs.Seek(_offset, SeekOrigin.Begin);
            var buffer = new byte[MaxTailReadBytes];
            int totalRead = 0;
            while (totalRead < MaxTailReadBytes)
            {
                int n = fs.Read(buffer, totalRead, MaxTailReadBytes - totalRead);
                if (n <= 0)
                {
                    break;
                }
                totalRead += n;
            }
            _offset += totalRead;

            if (totalRead == 0)
            {
                return default;
            }

            var combined = new byte[_pending.Length + totalRead];
            Buffer.BlockCopy(_pending, 0, combined, 0, _pending.Length);
            Buffer.BlockCopy(buffer, 0, combined, _pending.Length, totalRead);

            int lineStart = 0;
            bool regionBlocked = false;
            bool proxyDropped = false;
            bool overloaded503 = false;
            bool quota429 = false;
            bool modelAnswered = false;

            for (int i = 0; i < combined.Length; i++)
            {
                if (combined[i] == (byte)'\n')
                {
                    var line = Encoding.UTF8.GetString(combined, lineStart, i - lineStart);
                    if ((line.Contains("user location is not supported for the api use", StringComparison.OrdinalIgnoreCase) &&
                         line.Contains("failed_precondition", StringComparison.OrdinalIgnoreCase)) ||
                        line.Contains("\"reason\": \"unsupported_location\"", StringComparison.OrdinalIgnoreCase))
                    {
                        regionBlocked = true;
                    }
                    if (line.Contains("stream reading error: unexpected eof", StringComparison.OrdinalIgnoreCase) ||
                        line.Contains("use of closed network connection", StringComparison.OrdinalIgnoreCase) ||
                        (line.Contains("streamgeneratecontent", StringComparison.OrdinalIgnoreCase) &&
                         (line.Contains("\": eof", StringComparison.OrdinalIgnoreCase) ||
                          line.Contains("unexpected eof", StringComparison.OrdinalIgnoreCase))))
                    {
                        proxyDropped = true;
                    }
                    if (line.Contains("unavailable (code 503)", StringComparison.OrdinalIgnoreCase) ||
                        line.Contains("experiencing high traffic", StringComparison.OrdinalIgnoreCase))
                    {
                        overloaded503 = true;
                    }
                    if (line.Contains("resource_exhausted (code 429)", StringComparison.OrdinalIgnoreCase))
                    {
                        quota429 = true;
                    }
                    if (line.Contains("streamgeneratecontent", StringComparison.OrdinalIgnoreCase) &&
                        line.Contains("responseid:", StringComparison.OrdinalIgnoreCase))
                    {
                        modelAnswered = true;
                    }
                    lineStart = i + 1;
                }
            }

            int rem = combined.Length - lineStart;
            if (rem > 0)
            {
                int keep = Math.Min(rem, MaxPendingBytes);
                _pending = new byte[keep];
                Buffer.BlockCopy(combined, combined.Length - keep, _pending, 0, keep);
            }
            else
            {
                _pending = [];
            }

            return new LogPollResult(regionBlocked, proxyDropped, overloaded503, quota429, modelAnswered);
        }
        catch
        {
            return default;
        }
    }
}
