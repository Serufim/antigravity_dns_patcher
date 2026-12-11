using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace AGUnlock.Core;

public sealed class HostResolveCache
{
    private readonly ConcurrentDictionary<string, IReadOnlySet<string>> _cache = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, Task<IReadOnlySet<string>>> _inflight = new(StringComparer.Ordinal);

    public async Task<IReadOnlySet<string>> GetAddressesAsync(
        string host,
        NetworkSnapshot network,
        IDirectHttpClient http,
        CancellationToken ct = default)
    {
        if (_cache.TryGetValue(host, out var hit))
        {
            return hit;
        }

        var task = _inflight.GetOrAdd(host, _key => Task.Run(async () =>
        {
            try
            {
                var found = new HashSet<string>(StringComparer.Ordinal);
                foreach (var refProvider in Constants.ReferenceProviders)
                {
                    ct.ThrowIfCancellationRequested();
                    var ips = await DnsEngine.ResolveWireAsync(host, refProvider, network, http, ct).ConfigureAwait(false);
                    foreach (var ip in ips)
                    {
                        found.Add(ip);
                    }
                }
                _cache[host] = found;
                return (IReadOnlySet<string>)found;
            }
            finally
            {
                _inflight.TryRemove(host, out _);
            }
        }, ct));

        return await task.ConfigureAwait(false);
    }
}

public static class DnsEngine
{
    private static readonly byte[] LargeProbePayload =
        Encoding.UTF8.GetBytes("{\"padding\":\"" + new string('a', 65536) + "\"}");

    public static async Task<string[]> ResolveWireAsync(
        string domain,
        DnsProvider provider,
        NetworkSnapshot network,
        IDirectHttpClient http,
        CancellationToken ct = default)
    {
        var (host, endpoint) = DnsWire.ValidateDohEndpoint(provider.Url);
        ushort ident = (ushort)RandomNumberGenerator.GetInt32(1, ushort.MaxValue + 1);
        var query = DnsWire.Base64UrlNoPad(DnsWire.BuildDnsQuery(domain, ident));

        foreach (var ip in provider.Bootstrap)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var reply = await http.SendAsync(
                    $"{endpoint}?dns={query}",
                    localSourceIp: network.PhysicalSourceIp,
                    resolve: (host, ip),
                    isDoh: true,
                    ct: ct).ConfigureAwait(false);

                var ctHeader = reply.ContentType.Split(';')[0].Trim().ToLowerInvariant();
                if (reply.StatusCode != 200 || ctHeader != "application/dns-message")
                {
                    continue;
                }

                var result = DnsWire.ParseDnsAnswers(reply.Body, domain, ident);
                if (result.Length > 0)
                {
                    return result;
                }
            }
            catch (OperationCanceledException)
            {
                throw new EngineCancelledException();
            }
            catch (EngineCancelledException)
            {
                throw;
            }
            catch
            {
                continue;
            }
        }

        return [];
    }

    public static async Task<string[]> ResolveDomainAsync(
        string domain,
        DnsProvider provider,
        NetworkSnapshot network,
        IDirectHttpClient http,
        HostResolveCache? cache = null,
        CancellationToken ct = default)
    {
        var (host, _) = DnsWire.ValidateDohEndpoint(provider.Url);
        var addresses = new List<string>(provider.Bootstrap);
        var referenceHosts = Constants.ReferenceProviders
            .Select(r => DnsWire.ValidateDohEndpoint(r.Url).Host)
            .ToHashSet(StringComparer.Ordinal);

        if (!referenceHosts.Contains(host))
        {
            IReadOnlySet<string> fresh;
            if (cache != null)
            {
                fresh = await cache.GetAddressesAsync(host, network, http, ct).ConfigureAwait(false);
            }
            else
            {
                var collected = new HashSet<string>(StringComparer.Ordinal);
                foreach (var refProvider in Constants.ReferenceProviders)
                {
                    var ips = await ResolveWireAsync(host, refProvider, network, http, ct).ConfigureAwait(false);
                    foreach (var ip in ips)
                    {
                        collected.Add(ip);
                    }
                }
                fresh = collected;
            }

            if (fresh.Count > 0)
            {
                var overlap = addresses.Where(fresh.Contains).ToList();
                var rest = fresh.Where(ip => !overlap.Contains(ip)).OrderBy(ip => ip, StringComparer.Ordinal).ToList();
                addresses = [.. overlap, .. rest];
            }
        }

        var resolvedProvider = provider with { Bootstrap = addresses };
        return await ResolveWireAsync(domain, resolvedProvider, network, http, ct).ConfigureAwait(false);
    }

    public static async Task<(bool Ok, double Elapsed, string Reason)> ProbeEndpointAsync(
        string domain,
        string ip,
        NetworkSnapshot network,
        IDirectHttpClient http,
        bool stable = false,
        CancellationToken ct = default)
    {
        try
        {
            var samples = new List<double>();
            int attempts = stable ? 3 : 1;
            for (int attempt = 0; attempt < attempts; attempt++)
            {
                ct.ThrowIfCancellationRequested();
                bool cloud = domain.Contains("cloudcode-pa.", StringComparison.Ordinal);
                string path = cloud ? "/v1internal:loadCodeAssist" : "/";
                var reply = await http.SendAsync(
                    $"https://{domain}{path}",
                    localSourceIp: network.ProbeSourceIp,
                    resolve: (domain, ip),
                    postJsonEmpty: cloud,
                    ct: ct).ConfigureAwait(false);

                if (!string.Equals(reply.PeerIp, ip, StringComparison.Ordinal))
                {
                    throw new EngineException("peer IP отличается от кандидата");
                }

                if (cloud)
                {
                    string? statusText = null;
                    try
                    {
                        using var doc = JsonDocument.Parse(reply.Body);
                        if (doc.RootElement.TryGetProperty("error", out var err) &&
                            err.TryGetProperty("status", out var st) &&
                            st.ValueKind == JsonValueKind.String)
                        {
                            statusText = st.GetString();
                        }
                        else
                        {
                            throw new EngineException("API вернул не JSON");
                        }
                    }
                    catch (JsonException)
                    {
                        throw new EngineException("API вернул не JSON");
                    }

                    if (reply.StatusCode != 401 || !string.Equals(statusText, "UNAUTHENTICATED", StringComparison.Ordinal))
                    {
                        throw new EngineException($"API HTTP {reply.StatusCode}: не ожидаемый анонимный ответ");
                    }
                }
                else if (reply.StatusCode is not (200 or 204 or 404))
                {
                    throw new EngineException($"HTTP {reply.StatusCode}");
                }

                samples.Add(reply.ElapsedSeconds);
                if (stable && attempt != attempts - 1)
                {
                    await Task.Delay(500, ct).ConfigureAwait(false);
                }
            }

            if (stable && domain.Contains("cloudcode-pa.", StringComparison.Ordinal))
            {
                try
                {
                    var largeReply = await http.SendAsync(
                        $"https://{domain}/v1internal:loadCodeAssist",
                        localSourceIp: network.ProbeSourceIp,
                        resolve: (domain, ip),
                        postJsonEmpty: true,
                        postBody: LargeProbePayload,
                        ct: ct).ConfigureAwait(false);

                    if (!string.Equals(largeReply.PeerIp, ip, StringComparison.Ordinal))
                    {
                        throw new EngineException("peer IP отличается от кандидата");
                    }

                    using var doc = JsonDocument.Parse(largeReply.Body);
                    var statusText = doc.RootElement.TryGetProperty("error", out var err) &&
                                     err.TryGetProperty("status", out var st) &&
                                     st.ValueKind == JsonValueKind.String
                        ? st.GetString()
                        : null;

                    if (largeReply.StatusCode != 401 || !string.Equals(statusText, "UNAUTHENTICATED", StringComparison.Ordinal))
                    {
                        throw new EngineException($"API HTTP {largeReply.StatusCode}");
                    }

                    samples.Add(largeReply.ElapsedSeconds);
                }
                catch (OperationCanceledException)
                {
                    throw new EngineCancelledException();
                }
                catch (EngineCancelledException)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    throw new EngineException($"Рвёт крупные запросы (64 КБ POST: {ex.Message})", ex);
                }
            }

            return (true, samples.Count > 0 ? samples.Max() : 0.0, "TLS/API transport OK; генерация не проверена");
        }
        catch (OperationCanceledException)
        {
            throw new EngineCancelledException();
        }
        catch (EngineCancelledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            return (false, double.PositiveInfinity, ex.Message);
        }
    }

    public static async Task<IReadOnlyList<IPv4Cidr>> LoadGoogleRangesAsync(
        NetworkSnapshot network,
        IDirectHttpClient http,
        CancellationToken ct = default)
    {
        var reply = await http.SendAsync(
            Constants.GoogleIpRangesUrl,
            localSourceIp: network.PhysicalSourceIp,
            ct: ct).ConfigureAwait(false);

        if (reply.StatusCode != 200)
        {
            throw new EngineException("Нет проверенного списка Google IP ranges");
        }

        var cidrs = new List<IPv4Cidr>();
        try
        {
            using var doc = JsonDocument.Parse(reply.Body);
            if (!doc.RootElement.TryGetProperty("prefixes", out var prefixes) || prefixes.ValueKind != JsonValueKind.Array)
            {
                throw new EngineException("Нет проверенного списка Google IP ranges");
            }
            foreach (var item in prefixes.EnumerateArray())
            {
                if (item.TryGetProperty("ipv4Prefix", out var p) &&
                    p.ValueKind == JsonValueKind.String &&
                    IPv4Cidr.TryParse(p.GetString()!, out var cidr))
                {
                    cidrs.Add(cidr);
                }
            }
        }
        catch (JsonException)
        {
            throw new EngineException("Нет проверенного списка Google IP ranges");
        }

        if (cidrs.Count == 0)
        {
            throw new EngineException("Нет проверенного списка Google IP ranges");
        }

        return cidrs;
    }

    public static bool IsGoogleRangeIp(string ip, IReadOnlyList<IPv4Cidr> ranges)
    {
        if (!DnsWire.TryParseIPv4UInt32(ip, out var num))
        {
            return false;
        }
        foreach (var r in ranges)
        {
            if (r.Contains(num))
            {
                return true;
            }
        }
        return false;
    }

    public static async Task<Dictionary<string, HashSet<string>>> ResolveReferencesAsync(
        IReadOnlyList<string> domains,
        NetworkSnapshot network,
        IDirectHttpClient http,
        CancellationToken ct = default)
    {
        var result = domains.ToDictionary(d => d, _ => new HashSet<string>(StringComparer.Ordinal), StringComparer.Ordinal);
        var tasks = new List<Task<(string Domain, string[] Ips)>>();

        foreach (var domain in domains)
        {
            foreach (var refProvider in Constants.ReferenceProviders)
            {
                tasks.Add(Task.Run(async () =>
                {
                    var ips = await ResolveWireAsync(domain, refProvider, network, http, ct).ConfigureAwait(false);
                    return (domain, ips);
                }, ct));
            }
        }

        var completed = await Task.WhenAll(tasks).ConfigureAwait(false);
        foreach (var (domain, ips) in completed)
        {
            foreach (var ip in ips)
            {
                result[domain].Add(ip);
            }
        }

        foreach (var domain in domains)
        {
            if (result[domain].Count == 0)
            {
                throw new EngineException($"{domain}: нет доверенного DNS-эталона");
            }
        }

        return result;
    }

    public static async Task<Dictionary<string, string>> DiscoverPlanAsync(
        NetworkSnapshot network,
        IReadOnlyList<DnsProvider> providers,
        IDirectHttpClient http,
        INetworkProvider networkProvider,
        IReadOnlyDictionary<string, string>? current = null,
        IReadOnlySet<string>? rejected = null,
        Action<string>? log = null,
        IReadOnlyList<string>? domains = null,
        CancellationToken ct = default)
    {
        domains ??= Constants.DesktopDomains;
        current ??= new Dictionary<string, string>(StringComparer.Ordinal);
        rejected ??= new HashSet<string>(StringComparer.Ordinal);

        if (providers.Count == 0)
        {
            throw new EngineException("Не выбраны DNS-провайдеры");
        }
        ct.ThrowIfCancellationRequested();

        var ranges = await LoadGoogleRangesAsync(network, http, ct).ConfigureAwait(false);
        var cache = new HostResolveCache();
        var allProviders = providers.Concat(Constants.ReferenceProviders).ToList();
        var refIds = Constants.ReferenceProviders.Select(r => r.Id).ToHashSet(StringComparer.Ordinal);

        var resolveTasks = new List<Task<(string Domain, string ProviderId, string[] Ips)>>();
        foreach (var d in domains)
        {
            foreach (var p in allProviders)
            {
                resolveTasks.Add(Task.Run(async () =>
                {
                    var ips = await ResolveDomainAsync(d, p, network, http, cache, ct).ConfigureAwait(false);
                    return (d, p.Id, ips);
                }, ct));
            }
        }

        var answers = await Task.WhenAll(resolveTasks).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        var plan = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var domain in domains)
        {
            var refs = answers
                .Where(a => a.Domain == domain && refIds.Contains(a.ProviderId))
                .SelectMany(a => a.Ips)
                .ToHashSet(StringComparer.Ordinal);

            if (refs.Count == 0)
            {
                throw new EngineException($"{domain}: нет доверенного DNS-эталона");
            }

            var candidateSet = new HashSet<string>(StringComparer.Ordinal);
            foreach (var p in providers)
            {
                var ips = answers.FirstOrDefault(a => a.Domain == domain && a.ProviderId == p.Id).Ips ?? [];
                log?.Invoke($"{domain} @ {p.Id}: {(ips.Length == 0 ? "нет ответа" : string.Join(", ", ips))}");
                foreach (var ip in ips)
                {
                    candidateSet.Add(ip);
                }
            }

            var candidates = candidateSet
                .Where(ip => !refs.Contains(ip) && !rejected.Contains(ip) && !IsGoogleRangeIp(ip, ranges))
                .OrderBy(ip => ip, StringComparer.Ordinal)
                .ToList();

            var probeTasks = candidates.Select(ip => Task.Run(async () =>
            {
                var res = await ProbeEndpointAsync(domain, ip, network, http, stable: true, ct: ct).ConfigureAwait(false);
                return (Ip: ip, res.Ok, res.Elapsed, res.Reason);
            }, ct)).ToList();

            var checkedItems = (await Task.WhenAll(probeTasks).ConfigureAwait(false))
                .OrderBy(x => x.Ip, StringComparer.Ordinal)
                .ToList();

            (int PreferPenalty, double Elapsed, string Ip)? best = null;
            current.TryGetValue(domain, out var currentIp);

            foreach (var item in checkedItems)
            {
                log?.Invoke($"{domain} {item.Ip}: {item.Reason}");
                if (!item.Ok)
                {
                    continue;
                }
                int penalty = item.Ip == currentIp ? 0 : 1;
                var cand = (penalty, item.Elapsed, item.Ip);
                if (best == null ||
                    cand.penalty < best.Value.PreferPenalty ||
                    (cand.penalty == best.Value.PreferPenalty && (cand.Elapsed < best.Value.Elapsed ||
                    (cand.Elapsed.Equals(best.Value.Elapsed) && string.CompareOrdinal(cand.Ip, best.Value.Ip) < 0))))
                {
                    best = cand;
                }
            }

            if (best == null)
            {
                throw new EngineException($"{domain}: доступных прокси нет; полный план не сформирован");
            }

            plan[domain] = best.Value.Ip;
        }

        var latestNetwork = await networkProvider.TryCaptureAsync(network.Mode, ct).ConfigureAwait(false);
        if (latestNetwork == null || latestNetwork != network)
        {
            throw new EngineException("Сеть изменилась во время проверки");
        }

        return plan;
    }

    public static async Task<bool> IsPlanHealthyAsync(
        IReadOnlyDictionary<string, string> pins,
        NetworkSnapshot network,
        IDirectHttpClient http,
        INetworkProvider networkProvider,
        IReadOnlyList<string>? domains = null,
        CancellationToken ct = default)
    {
        domains ??= Constants.DesktopDomains;
        if (pins.Count != domains.Count || !domains.All(pins.ContainsKey))
        {
            return false;
        }

        var latestNetwork = await networkProvider.TryCaptureAsync(network.Mode, ct).ConfigureAwait(false);
        if (latestNetwork == null || latestNetwork != network)
        {
            return false;
        }

        foreach (var ip in pins.Values)
        {
            if (!await networkProvider.RouteMatchesAsync(network, ip, ct).ConfigureAwait(false))
            {
                return false;
            }
        }

        try
        {
            var checks = pins.Select(kv => ProbeEndpointAsync(kv.Key, kv.Value, network, http, stable: false, ct: ct));
            var results = await Task.WhenAll(checks).ConfigureAwait(false);
            return results.All(r => r.Ok);
        }
        catch
        {
            return false;
        }
    }

    public static async Task<ProbeResult> ProbeProviderAsync(
        DnsProvider provider,
        NetworkSnapshot network,
        IReadOnlyDictionary<string, HashSet<string>> references,
        IReadOnlyList<IPv4Cidr> ranges,
        IDirectHttpClient http,
        HostResolveCache? cache = null,
        bool stable = false,
        IReadOnlyList<string>? domains = null,
        CancellationToken ct = default)
    {
        domains ??= Constants.DesktopDomains;
        var answers = new Dictionary<string, string[]>(StringComparer.Ordinal);
        var resolveTasks = domains.Select(async d => (d, await ResolveDomainAsync(d, provider, network, http, cache, ct).ConfigureAwait(false)));
        foreach (var (d, ips) in await Task.WhenAll(resolveTasks).ConfigureAwait(false))
        {
            answers[d] = ips;
        }

        var selected = new Dictionary<string, string>(StringComparer.Ordinal);
        var latencies = new List<double>();
        var reasons = new List<string>();
        bool hasAnyDns = false;
        bool hasGoogleOnly = false;

        foreach (var domain in domains)
        {
            ct.ThrowIfCancellationRequested();
            var ips = answers.GetValueOrDefault(domain, []);
            if (ips.Length == 0)
            {
                reasons.Add($"{domain}: DNS не ответил");
                continue;
            }

            hasAnyDns = true;
            var refs = references.GetValueOrDefault(domain) ?? [];
            var candidates = ips
                .Where(ip => !refs.Contains(ip) && !IsGoogleRangeIp(ip, ranges))
                .OrderBy(ip => ip, StringComparer.Ordinal)
                .ToList();

            if (candidates.Count == 0)
            {
                hasGoogleOnly = true;
                reasons.Add($"{domain}: вернул обычный IP Google");
                continue;
            }

            var probeTasks = candidates.Select(async ip =>
            {
                var res = await ProbeEndpointAsync(domain, ip, network, http, stable, ct).ConfigureAwait(false);
                return (Ip: ip, res.Ok, res.Elapsed, res.Reason);
            });
            var checkedList = await Task.WhenAll(probeTasks).ConfigureAwait(false);

            var best = checkedList.Where(c => c.Ok).OrderBy(c => c.Elapsed).FirstOrDefault();
            if (best.Ip != null)
            {
                selected[domain] = best.Ip;
                latencies.Add(best.Elapsed);
            }
            else
            {
                foreach (var item in checkedList)
                {
                    reasons.Add($"{domain} {item.Ip}: {item.Reason}");
                }
            }
        }

        if (selected.Count == domains.Count)
        {
            int ms = Math.Max(1, (int)Math.Round((latencies.Count > 0 ? latencies.Max() : 0.0) * 1000.0));
            return new ProbeResult(true, "ok", ms, selected, $"✓ DNS / TLS / API доступны ({ms} мс)");
        }

        var joined = string.Join("; ", reasons);
        if (hasGoogleOnly && !joined.Contains("exit ", StringComparison.Ordinal) && !joined.Contains("HTTP", StringComparison.Ordinal) && !joined.Contains("JSON", StringComparison.Ordinal))
        {
            return new ProbeResult(false, "google_only", null, selected, "⚠ Не поддерживает Antigravity (обычный IP Google)");
        }
        if (!hasAnyDns)
        {
            return new ProbeResult(false, "no_dns", null, selected, "✕ DNS не ответил (тайм-аут или блокировка)");
        }
        if (joined.Contains("exit 60", StringComparison.Ordinal))
        {
            return new ProbeResult(false, "tls_error", null, selected, "✕ Ошибка TLS-сертификата прокси");
        }
        if (joined.Contains("exit 28", StringComparison.Ordinal))
        {
            return new ProbeResult(false, "proxy_timeout", null, selected, "✕ Прокси недоступен (тайм-аут)");
        }

        return new ProbeResult(false, "api_error", null, selected, "✕ " + (reasons.FirstOrDefault() ?? "План не прошёл проверку"));
    }
}
