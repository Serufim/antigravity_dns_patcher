using System.Net.Http.Headers;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;

namespace AGUnlock.Core;

public sealed record UpdateInfo(
    string Version,
    string TagName,
    string ReleaseUrl,
    string AssetName,
    string AssetDownloadUrl,
    string? ChecksumsUrl);

public static class AppUpdater
{
    private const string ReleasesApiUrl = "https://api.github.com/repos/Serufim/antigravity_dns_patcher/releases?per_page=10";
    private const string AllowedDownloadPrefix = "https://github.com/Serufim/antigravity_dns_patcher/releases/download/";

    public static string CurrentVersion
    {
        get
        {
            var asm = Assembly.GetEntryAssembly() ?? typeof(AppUpdater).Assembly;
            var infoVer = asm.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
            if (!string.IsNullOrWhiteSpace(infoVer))
            {
                var plusIdx = infoVer.IndexOf('+', StringComparison.Ordinal);
                var cleaned = plusIdx > 0 ? infoVer[..plusIdx] : infoVer;
                if (TryParseSemVer(cleaned, out var parsed))
                {
                    return $"{parsed.Major}.{parsed.Minor}.{parsed.Patch}";
                }
            }
            var v = asm.GetName().Version;
            if (v != null && (v.Major > 0 || v.Minor > 0 || v.Build > 0))
            {
                return $"{v.Major}.{v.Minor}.{Math.Max(0, v.Build)}";
            }
            return "2.1.0";
        }
    }

    public static bool TryParseSemVer(string? raw, out (int Major, int Minor, int Patch) ver)
    {
        ver = default;
        if (string.IsNullOrWhiteSpace(raw))
        {
            return false;
        }

        var s = raw.Trim();
        foreach (var prefix in new[] { "win-v", "mac-v", "v", "V" })
        {
            if (s.StartsWith(prefix, StringComparison.Ordinal))
            {
                s = s[prefix.Length..];
                break;
            }
        }

        int cut = s.IndexOfAny(['-', '+']);
        if (cut >= 0)
        {
            s = s[..cut];
        }

        var parts = s.Split('.');
        if (parts.Length is < 2 or > 4)
        {
            return false;
        }
        if (!int.TryParse(parts[0], out int major) || major < 0 ||
            !int.TryParse(parts[1], out int minor) || minor < 0)
        {
            return false;
        }
        int patch = 0;
        if (parts.Length >= 3 && (!int.TryParse(parts[2], out patch) || patch < 0))
        {
            return false;
        }

        ver = (major, minor, patch);
        return true;
    }

    public static bool IsNewerVersion(string candidate, string current)
    {
        if (!TryParseSemVer(candidate, out var c) || !TryParseSemVer(current, out var cur))
        {
            return false;
        }
        if (c.Major != cur.Major) return c.Major > cur.Major;
        if (c.Minor != cur.Minor) return c.Minor > cur.Minor;
        return c.Patch > cur.Patch;
    }

    public static bool IsAllowedDownloadUrl(string? url)
    {
        return !string.IsNullOrWhiteSpace(url) &&
               url.StartsWith(AllowedDownloadPrefix, StringComparison.OrdinalIgnoreCase);
    }

    public static UpdateInfo? SelectReleaseFromJson(
        string json,
        string currentVersion,
        string? requiredAssetName = null)
    {
        using var doc = JsonDocument.Parse(json);
        if (doc.RootElement.ValueKind != JsonValueKind.Array)
        {
            return null;
        }

        foreach (var rel in doc.RootElement.EnumerateArray())
        {
            if (rel.TryGetProperty("draft", out var draft) && draft.ValueKind == JsonValueKind.True)
            {
                continue;
            }
            if (rel.TryGetProperty("prerelease", out var pre) && pre.ValueKind == JsonValueKind.True)
            {
                continue;
            }

            var tag = rel.TryGetProperty("tag_name", out var tagEl) && tagEl.ValueKind == JsonValueKind.String
                ? tagEl.GetString() ?? string.Empty
                : string.Empty;
            if (!TryParseSemVer(tag, out var parsed) || !IsNewerVersion(tag, currentVersion))
            {
                continue;
            }

            if (!rel.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array)
            {
                continue;
            }

            string? setupName = null;
            string? setupUrl = null;
            string? zipName = null;
            string? zipUrl = null;
            string? exactUrl = null;
            string? checksumsUrl = null;

            foreach (var asset in assets.EnumerateArray())
            {
                var name = asset.TryGetProperty("name", out var nEl) && nEl.ValueKind == JsonValueKind.String
                    ? nEl.GetString() ?? string.Empty
                    : string.Empty;
                var dl = asset.TryGetProperty("browser_download_url", out var dEl) && dEl.ValueKind == JsonValueKind.String
                    ? dEl.GetString() ?? string.Empty
                    : string.Empty;

                if (!IsAllowedDownloadUrl(dl))
                {
                    continue;
                }

                if (requiredAssetName != null)
                {
                    if (string.Equals(name, requiredAssetName, StringComparison.OrdinalIgnoreCase))
                    {
                        exactUrl = dl;
                    }
                }
                else
                {
                    if (name.StartsWith("AG-unlock-setup-", StringComparison.OrdinalIgnoreCase) &&
                        name.EndsWith("-x64.exe", StringComparison.OrdinalIgnoreCase))
                    {
                        setupName = name;
                        setupUrl = dl;
                    }
                    else if (string.Equals(name, "AG-unlock-windows-x64.zip", StringComparison.OrdinalIgnoreCase))
                    {
                        zipName = name;
                        zipUrl = dl;
                    }
                }

                if (string.Equals(name, "SHA256SUMS.txt", StringComparison.OrdinalIgnoreCase))
                {
                    checksumsUrl = dl;
                }
            }

            string? chosenName = requiredAssetName != null
                ? (exactUrl != null ? requiredAssetName : null)
                : (setupUrl != null ? setupName : zipName);
            string? chosenUrl = requiredAssetName != null
                ? exactUrl
                : (setupUrl ?? zipUrl);

            if (chosenName == null || chosenUrl == null)
            {
                continue;
            }

            var htmlUrl = rel.TryGetProperty("html_url", out var hEl) && hEl.ValueKind == JsonValueKind.String
                ? hEl.GetString() ?? $"https://github.com/Serufim/antigravity_dns_patcher/releases/tag/{tag}"
                : $"https://github.com/Serufim/antigravity_dns_patcher/releases/tag/{tag}";

            return new UpdateInfo(
                $"{parsed.Major}.{parsed.Minor}.{parsed.Patch}",
                tag,
                htmlUrl,
                chosenName,
                chosenUrl,
                checksumsUrl);
        }

        return null;
    }

    public static bool VerifySha256(string filePath, string assetName, string checksumsText)
    {
        if (!File.Exists(filePath) || string.IsNullOrWhiteSpace(checksumsText))
        {
            return false;
        }

        string actualHex;
        using (var fs = File.OpenRead(filePath))
        {
            var hash = SHA256.HashData(fs);
            actualHex = Convert.ToHexString(hash).ToLowerInvariant();
        }

        foreach (var rawLine in checksumsText.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var line = rawLine.Trim();
            if (string.IsNullOrEmpty(line))
            {
                continue;
            }
            var parts = line.Split([' ', '\t'], 2, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length != 2)
            {
                continue;
            }
            var expectedHex = parts[0].Trim().ToLowerInvariant();
            var name = parts[1].Trim().TrimStart('*');
            if (string.Equals(name, assetName, StringComparison.OrdinalIgnoreCase))
            {
                return string.Equals(actualHex, expectedHex, StringComparison.OrdinalIgnoreCase);
            }
        }

        return false;
    }

    public static async Task<UpdateInfo?> CheckLatestReleaseAsync(string currentVersion, CancellationToken ct = default)
    {
        using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(8) };
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("AG-unlock", currentVersion));
        client.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));

        using var resp = await client.GetAsync(ReleasesApiUrl, ct).ConfigureAwait(false);
        if (!resp.IsSuccessStatusCode)
        {
            throw new EngineException($"GitHub API вернул HTTP {(int)resp.StatusCode}");
        }

        var json = await resp.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
        return SelectReleaseFromJson(json, currentVersion);
    }
}
