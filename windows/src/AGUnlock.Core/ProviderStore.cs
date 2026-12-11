using System.Text;
using System.Text.Json;

namespace AGUnlock.Core;

public sealed class ProviderStore
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
    };

    public string SupportDir { get; }
    public string CustomFile { get; }
    public string SyncedFile { get; }

    public ProviderStore(string? supportDir = null)
    {
        if (string.IsNullOrWhiteSpace(supportDir))
        {
            var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            SupportDir = Path.Combine(appData, "AG unlock");
        }
        else
        {
            SupportDir = supportDir;
        }

        CustomFile = Path.Combine(SupportDir, "antigravity_dns.txt");
        SyncedFile = Path.Combine(SupportDir, "synced_dns.json");

        Directory.CreateDirectory(SupportDir);
        if (!File.Exists(CustomFile))
        {
            File.WriteAllText(CustomFile, "# Свои DoH URL: один полный https:// адрес на строку.\n", Encoding.UTF8);
        }
    }

    public List<DnsProvider> LoadSynced()
    {
        if (!File.Exists(SyncedFile))
        {
            return [];
        }

        try
        {
            var json = File.ReadAllText(SyncedFile, Encoding.UTF8);
            var payload = JsonSerializer.Deserialize<SyncedPayload>(json);
            if (payload?.Providers == null)
            {
                return [];
            }

            var list = new List<DnsProvider>();
            foreach (var entry in payload.Providers)
            {
                var trimmed = (entry.Url ?? string.Empty).Trim();
                try
                {
                    var (_, canonical) = DnsWire.ValidateDohEndpoint(trimmed);
                    var bootstrap = (entry.Bootstrap ?? []).Where(DnsWire.IsPublicIPv4).ToList();
                    list.Add(new DnsProvider(canonical, canonical, bootstrap, "synced"));
                }
                catch
                {
                    continue;
                }
            }
            return list;
        }
        catch
        {
            return [];
        }
    }

    public List<DnsProvider> LoadProviders()
    {
        var custom = new List<DnsProvider>();
        if (File.Exists(CustomFile))
        {
            var lines = File.ReadAllLines(CustomFile, Encoding.UTF8);
            for (int i = 0; i < lines.Length; i++)
            {
                var value = lines[i].Trim();
                if (string.IsNullOrEmpty(value) || value.StartsWith('#'))
                {
                    continue;
                }
                if (!value.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                {
                    throw new EngineException($"antigravity_dns.txt, строка {i + 1}: Вставь DoH URL с https://, а не имя DoT");
                }
                var (_, url) = DnsWire.ValidateDohEndpoint(value);
                custom.Add(new DnsProvider(url, url, [], "custom"));
            }
        }

        var result = new List<DnsProvider>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var p in custom.Concat(LoadSynced()).Concat(Constants.BuiltinProviders))
        {
            try
            {
                var (_, url) = DnsWire.ValidateDohEndpoint(p.Url);
                if (seen.Add(url))
                {
                    result.Add(p);
                }
            }
            catch
            {
                continue;
            }
        }
        return result;
    }

    public List<DnsProvider> SaveCustom(string rawUrl, bool remove)
    {
        var trimmed = rawUrl.Trim();
        if (!trimmed.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            throw new EngineException("Добавь полный DoH URL: https://сервер/путь");
        }
        DnsWire.ValidateDohEndpoint(trimmed);

        var lines = File.Exists(CustomFile)
            ? File.ReadAllLines(CustomFile, Encoding.UTF8).ToList()
            : [];

        if (remove)
        {
            lines.RemoveAll(l => string.Equals(l.Trim(), trimmed, StringComparison.Ordinal));
        }
        else if (!lines.Any(l => string.Equals(l.Trim(), trimmed, StringComparison.Ordinal)))
        {
            lines.Add(trimmed);
        }

        var content = string.Join('\n', lines) + "\n";
        AtomicWriteUserFile(CustomFile, Encoding.UTF8.GetBytes(content));
        return LoadProviders();
    }

    public async Task<(SyncReport Report, List<DnsProvider> Providers)> SyncOnlineAsync(
        IDirectHttpClient http,
        INetworkProvider networkProvider,
        bool includeFancy = true,
        CancellationToken ct = default)
    {
        var network = await networkProvider.CaptureAsync("auto", ct).ConfigureAwait(false);
        var warnings = new List<string>();
        var entries = new List<SyncedEntry>();
        bool curatedOk = false;

        try
        {
            var reply = await http.SendAsync(Constants.CuratedFeedUrl, localSourceIp: network.PhysicalSourceIp, ct: ct).ConfigureAwait(false);
            if (reply.StatusCode != 200)
            {
                throw new EngineException($"HTTP {reply.StatusCode}");
            }

            using var doc = JsonDocument.Parse(reply.Body);
            if (!doc.RootElement.TryGetProperty("providers", out var list) || list.ValueKind != JsonValueKind.Array)
            {
                throw new EngineException("неверный формат providers.json");
            }

            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var item in list.EnumerateArray())
            {
                if (!item.TryGetProperty("url", out var urlEl) || urlEl.ValueKind != JsonValueKind.String)
                {
                    continue;
                }
                var rawUrl = urlEl.GetString()!.Trim();
                string url;
                try
                {
                    (_, url) = DnsWire.ValidateDohEndpoint(rawUrl);
                }
                catch
                {
                    continue;
                }
                if (!seen.Add(url))
                {
                    continue;
                }

                var bootstrap = new List<string>();
                if (item.TryGetProperty("bootstrap", out var bsEl) && bsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (var b in bsEl.EnumerateArray())
                    {
                        if (b.ValueKind == JsonValueKind.String && DnsWire.IsPublicIPv4(b.GetString()!))
                        {
                            bootstrap.Add(b.GetString()!);
                        }
                    }
                }

                var name = item.TryGetProperty("name", out var nameEl) && nameEl.ValueKind == JsonValueKind.String
                    ? nameEl.GetString()!
                    : url;
                var source = item.TryGetProperty("source", out var srcEl) && srcEl.ValueKind == JsonValueKind.String
                    ? srcEl.GetString()!
                    : "curated";

                entries.Add(new SyncedEntry(url, name, bootstrap, source));
            }

            if (entries.Count == 0)
            {
                throw new EngineException("пустой список");
            }
            curatedOk = true;
        }
        catch (Exception ex) when (ex is not OperationCanceledException and not EngineCancelledException)
        {
            warnings.Add($"Основной список из сети недоступен ({ex.Message}); использован встроенный резерв.");
            entries = Constants.BuiltinProviders
                .Select(p => new SyncedEntry(p.Url, p.Id, p.Bootstrap, "builtin"))
                .ToList();
        }

        int curatedCount = entries.Count;
        var seenUrls = entries.Select(e => e.Url).ToHashSet(StringComparer.Ordinal);
        bool fancyOk = false;
        int fancyChecked = 0;
        int fancyAdded = 0;
        int fancySkippedGoogle = 0;
        int fancyUnreachable = 0;

        if (includeFancy)
        {
            try
            {
                var reply = await http.SendAsync(Constants.FancyFeedUrl, localSourceIp: network.PhysicalSourceIp, ct: ct).ConfigureAwait(false);
                if (reply.StatusCode != 200)
                {
                    throw new EngineException($"HTTP {reply.StatusCode}");
                }

                using var doc = JsonDocument.Parse(reply.Body);
                if (doc.RootElement.ValueKind != JsonValueKind.Array)
                {
                    throw new EngineException("неверный формат RussiaFancyLists");
                }

                fancyOk = true;
                var candidates = new List<SyncedEntry>();
                foreach (var item in doc.RootElement.EnumerateArray())
                {
                    if (!item.TryGetProperty("doh_endpoints", out var eps) || eps.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }
                    var name = item.TryGetProperty("name", out var nEl) && nEl.ValueKind == JsonValueKind.String
                        ? nEl.GetString()!
                        : (item.TryGetProperty("key", out var kEl) && kEl.ValueKind == JsonValueKind.String ? kEl.GetString()! : string.Empty);

                    foreach (var prop in eps.EnumerateObject())
                    {
                        if (prop.Value.ValueKind != JsonValueKind.String)
                        {
                            continue;
                        }
                        var rawUrl = prop.Value.GetString()!.Trim();
                        string url;
                        try
                        {
                            (_, url) = DnsWire.ValidateDohEndpoint(rawUrl);
                        }
                        catch
                        {
                            continue;
                        }
                        if (seenUrls.Add(url))
                        {
                            candidates.Add(new SyncedEntry(url, string.IsNullOrEmpty(name) ? url : name, [], "RussiaFancyLists"));
                        }
                    }
                }

                if (candidates.Count > 0)
                {
                    var targetDomain = Constants.DesktopDomains[0];
                    var ranges = await DnsEngine.LoadGoogleRangesAsync(network, http, ct).ConfigureAwait(false);
                    var refsDict = await DnsEngine.ResolveReferencesAsync([targetDomain], network, http, ct).ConfigureAwait(false);
                    var refs = refsDict.GetValueOrDefault(targetDomain) ?? [];
                    var cache = new HostResolveCache();

                    var outcomes = await Task.WhenAll(candidates.Select(async cand =>
                    {
                        var p = new DnsProvider(cand.Url, cand.Url, [], "synced");
                        var ips = await DnsEngine.ResolveDomainAsync(targetDomain, p, network, http, cache, ct).ConfigureAwait(false);
                        if (ips.Length == 0)
                        {
                            return (Kind: 2, Entry: (SyncedEntry?)null);
                        }
                        var proxyIps = ips.Where(ip => !refs.Contains(ip) && !DnsEngine.IsGoogleRangeIp(ip, ranges)).ToList();
                        if (proxyIps.Count == 0)
                        {
                            return (Kind: 1, Entry: (SyncedEntry?)null);
                        }
                        var (host, _) = DnsWire.ValidateDohEndpoint(cand.Url);
                        var fresh = (await cache.GetAddressesAsync(host, network, http, ct).ConfigureAwait(false))
                            .OrderBy(ip => ip, StringComparer.Ordinal)
                            .ToList();
                        return (Kind: 0, Entry: (SyncedEntry?)new SyncedEntry(cand.Url, cand.Name, fresh, "RussiaFancyLists"));
                    })).ConfigureAwait(false);

                    foreach (var (kind, entry) in outcomes)
                    {
                        fancyChecked++;
                        if (kind == 0 && entry != null)
                        {
                            entries.Add(entry);
                            fancyAdded++;
                        }
                        else if (kind == 1)
                        {
                            fancySkippedGoogle++;
                        }
                        else
                        {
                            fancyUnreachable++;
                        }
                    }
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException and not EngineCancelledException)
            {
                warnings.Add($"RussiaFancyLists недоступен ({ex.Message}).");
            }
        }

        if (!curatedOk && (!includeFancy || !fancyOk))
        {
            throw new EngineException("Не удалось загрузить списки DNS из сети");
        }

        var payload = new SyncedPayload(1, DateTimeOffset.UtcNow.ToString("O"), entries);
        var jsonBytes = JsonSerializer.SerializeToUtf8Bytes(payload, JsonOptions);
        AtomicWriteUserFile(SyncedFile, jsonBytes);

        var report = new SyncReport(
            curatedCount,
            fancyChecked,
            fancyAdded,
            fancySkippedGoogle,
            fancyUnreachable,
            warnings,
            entries.Count);

        return (report, LoadProviders());
    }

    private static void AtomicWriteUserFile(string path, byte[] data)
    {
        var dir = Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(dir);
        var tmp = Path.Combine(dir, $".{Path.GetFileName(path)}.tmp-{Guid.NewGuid():N}");
        try
        {
            File.WriteAllBytes(tmp, data);
            File.Move(tmp, path, overwrite: true);
        }
        catch
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
            throw new EngineException($"Не удалось сохранить файл {Path.GetFileName(path)}");
        }
    }
}
