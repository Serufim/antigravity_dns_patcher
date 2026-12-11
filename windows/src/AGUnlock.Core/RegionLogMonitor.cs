using System.Text;

namespace AGUnlock.Core;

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
    {
        var candidates = new List<string>();
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

        foreach (var root in new[] { appData, localAppData })
        {
            if (string.IsNullOrWhiteSpace(root))
            {
                continue;
            }
            var logsDir = Path.Combine(root, "Antigravity", "logs");
            if (!Directory.Exists(logsDir))
            {
                continue;
            }
            try
            {
                foreach (var file in Directory.EnumerateFiles(logsDir, "language_server*.log", SearchOption.AllDirectories))
                {
                    candidates.Add(file);
                }
            }
            catch
            {
                // Ignore inaccessible subdirectories
            }
        }

        return candidates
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

    public bool Failed()
    {
        var latestPath = _pathResolver();
        if (string.IsNullOrEmpty(latestPath) || !File.Exists(latestPath))
        {
            return false;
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
                return false;
            }

            var combined = new byte[_pending.Length + totalRead];
            Buffer.BlockCopy(_pending, 0, combined, 0, _pending.Length);
            Buffer.BlockCopy(buffer, 0, combined, _pending.Length, totalRead);

            int lineStart = 0;
            bool detected = false;
            for (int i = 0; i < combined.Length; i++)
            {
                if (combined[i] == (byte)'\n')
                {
                    var line = Encoding.UTF8.GetString(combined, lineStart, i - lineStart);
                    if (line.Contains("User location is not supported for the API use", StringComparison.Ordinal) &&
                        line.Contains("FAILED_PRECONDITION", StringComparison.Ordinal))
                    {
                        detected = true;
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

            return detected;
        }
        catch
        {
            return false;
        }
    }
}
