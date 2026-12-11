using System.Text.Json.Serialization;

namespace AGUnlock.Core;

public static class Constants
{
    public const string ExpectedHelperVersion = "1";
    public const string PipeName = "AGUnlockHostsV1";
    public const string ServiceName = "AGUnlockHostsService";

    public const string CuratedFeedUrl = "https://raw.githubusercontent.com/Serufim/antigravity_dns_patcher/main/providers.json";
    public const string FancyFeedUrl = "https://raw.githubusercontent.com/Noktomezo/RussiaFancyLists/main/src/russiafancylists/config/providers.json";
    public const string GoogleIpRangesUrl = "https://www.gstatic.com/ipranges/goog.json";

    public static readonly string[] DesktopDomains =
    [
        "daily-cloudcode-pa.googleapis.com",
        "generativelanguage.googleapis.com",
    ];

    public static readonly HashSet<string> AllowedHostsDomains = new(StringComparer.Ordinal)
    {
        "daily-cloudcode-pa.googleapis.com",
        "generativelanguage.googleapis.com",
        "cloudcode-pa.googleapis.com",
    };

    public static readonly IReadOnlyList<DnsProvider> BuiltinProviders =
    [
        new("dns.zapret.moe", "https://dns.zapret.moe/dns-query", ["188.114.96.12", "188.114.97.12", "104.21.15.208", "172.67.164.60"], "builtin"),
        new("dns.dagami.ru", "https://dns.dagami.ru/dns-query", ["48.102.213.179"], "builtin"),
        new("dns.geohide.ru", "https://dns.geohide.ru/dns-query", ["37.230.192.51", "45.155.204.190"], "builtin"),
        new("dns.malw.link", "https://dns.malw.link/dns-query", ["164.5.224.81", "179.254.166.171"], "builtin"),
        new("eu.geohide.ru", "https://eu.geohide.ru/dns-query", ["143.20.64.192", "5.175.161.3", "37.221.93.128", "5.175.161.40", "37.221.93.141", "31.25.239.132", "45.13.237.213"], "builtin"),
        new("us.geohide.ru", "https://us.geohide.ru/dns-query", ["192.255.159.241", "192.255.159.240", "192.3.233.253", "107.175.76.134"], "builtin"),
        new("dns.bezmezhau.com", "https://dns.bezmezhau.com/dns-query", ["143.20.64.55"], "builtin"),
        new("test-dns.dagami.ru", "https://test-dns.dagami.ru/dns-query", ["179.254.186.80", "45.86.72.85"], "builtin"),
        new("dns.dns-ai.ru", "https://dns.dns-ai.ru/dns-query", ["194.87.196.13", "45.151.102.219"], "builtin"),
    ];

    public static readonly IReadOnlyList<DnsProvider> ReferenceProviders =
    [
        new("dns.google", "https://dns.google/dns-query", ["8.8.8.8", "8.8.4.4"], "reference"),
        new("cloudflare-dns.com", "https://cloudflare-dns.com/dns-query", ["1.1.1.1", "1.0.0.1"], "reference"),
    ];
}

public sealed record DnsProvider(string Id, string Url, IReadOnlyList<string> Bootstrap, string Origin)
{
    public bool Custom => Origin == "custom";

    public string OriginDescription => Origin switch
    {
        "custom" => "Свой DNS",
        "synced" => "Из сети",
        _ => "Встроенный резерв",
    };
}

public class EngineException : Exception
{
    public EngineException(string message) : base(message) { }
    public EngineException(string message, Exception inner) : base(message, inner) { }
}

public sealed class EngineCancelledException : EngineException
{
    public EngineCancelledException(string message = "Остановлено пользователем") : base(message) { }
}

public sealed record DirectHttpResponse(int StatusCode, string PeerIp, double ElapsedSeconds, string ContentType, byte[] Body);

public sealed record HelperStatus(bool Installed, bool Ready, bool Bundled, string Version);

public sealed record ProbeResult(bool Ok, string Status, int? LatencyMs, IReadOnlyDictionary<string, string> Plan, string Message);

public sealed record SyncReport(
    int CuratedCount,
    int FancyChecked,
    int FancyAdded,
    int FancySkippedGoogle,
    int FancyUnreachable,
    IReadOnlyList<string> Warnings,
    int Total);

public sealed record SyncedEntry(
    [property: JsonPropertyName("url")] string Url,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("bootstrap")] IReadOnlyList<string> Bootstrap,
    [property: JsonPropertyName("source")] string Source);

public sealed record SyncedPayload(
    [property: JsonPropertyName("version")] int Version,
    [property: JsonPropertyName("updated_at")] string UpdatedAt,
    [property: JsonPropertyName("providers")] IReadOnlyList<SyncedEntry> Providers);
