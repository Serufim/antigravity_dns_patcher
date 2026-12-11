import Foundation
import Darwin

let DESKTOP_DOMAINS = [
    "daily-cloudcode-pa.googleapis.com",
    "generativelanguage.googleapis.com",
]

let CURATED_FEED_URL = "https://raw.githubusercontent.com/Serufim/antigravity_dns_patcher/main/providers.json"
let FANCY_FEED_URL = "https://raw.githubusercontent.com/Noktomezo/RussiaFancyLists/main/src/russiafancylists/config/providers.json"
let RELEASES_API_URL = "https://api.github.com/repos/Serufim/antigravity_dns_patcher/releases?per_page=10"
let APP_VERSION = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.1.0"
let SYSTEM_HELPER_PATH = "/Library/PrivilegedHelperTools/local.antigravity.dns.hosts"
let EXPECTED_HELPER_VERSION = "1"

struct DNSProvider: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let url: String
    let bootstrap: [String]
    let origin: String

    var custom: Bool { origin == "custom" }

    var originDescription: String {
        switch origin {
        case "custom": return "Свой DNS"
        case "synced": return "Из сети"
        default: return "Встроенный резерв"
        }
    }
}

let BUILTIN_PROVIDERS: [DNSProvider] = [
    DNSProvider(id: "dns.zapret.moe", url: "https://dns.zapret.moe/dns-query",
                bootstrap: ["188.114.96.12", "188.114.97.12", "104.21.15.208", "172.67.164.60"], origin: "builtin"),
    DNSProvider(id: "dns.dagami.ru", url: "https://dns.dagami.ru/dns-query",
                bootstrap: ["48.102.213.179"], origin: "builtin"),
    DNSProvider(id: "dns.geohide.ru", url: "https://dns.geohide.ru/dns-query",
                bootstrap: ["37.230.192.51", "45.155.204.190"], origin: "builtin"),
    DNSProvider(id: "dns.malw.link", url: "https://dns.malw.link/dns-query",
                bootstrap: ["164.5.224.81", "179.254.166.171"], origin: "builtin"),
    DNSProvider(id: "eu.geohide.ru", url: "https://eu.geohide.ru/dns-query",
                bootstrap: ["143.20.64.192", "5.175.161.3", "37.221.93.128", "5.175.161.40", "37.221.93.141", "31.25.239.132", "45.13.237.213"], origin: "builtin"),
    DNSProvider(id: "us.geohide.ru", url: "https://us.geohide.ru/dns-query",
                bootstrap: ["192.255.159.241", "192.255.159.240", "192.3.233.253", "107.175.76.134"], origin: "builtin"),
    DNSProvider(id: "dns.bezmezhau.com", url: "https://dns.bezmezhau.com/dns-query",
                bootstrap: ["143.20.64.55"], origin: "builtin"),
    DNSProvider(id: "test-dns.dagami.ru", url: "https://test-dns.dagami.ru/dns-query",
                bootstrap: ["179.254.186.80", "45.86.72.85"], origin: "builtin"),
    DNSProvider(id: "dns.dns-ai.ru", url: "https://dns.dns-ai.ru/dns-query",
                bootstrap: ["194.87.196.13", "45.151.102.219"], origin: "builtin"),
]

let REFERENCE_PROVIDERS: [DNSProvider] = [
    DNSProvider(id: "dns.google", url: "https://dns.google/dns-query", bootstrap: ["8.8.8.8", "8.8.4.4"], origin: "reference"),
    DNSProvider(id: "cloudflare-dns.com", url: "https://cloudflare-dns.com/dns-query", bootstrap: ["1.1.1.1", "1.0.0.1"], origin: "reference"),
]

enum EngineError: LocalizedError {
    case failure(String)
    case cancelled(String)

    var errorDescription: String? {
        switch self {
        case .failure(let msg): return msg
        case .cancelled(let msg): return msg
        }
    }
}

struct CurlReply: Sendable {
    let code: Int
    let peer: String
    let elapsed: Double
    let contentType: String
    let body: Data
}

struct HelperStatus: Sendable {
    let installed: Bool
    let ready: Bool
    let bundled: Bool
    let version: String
}

struct ProbeResult: Sendable {
    let ok: Bool
    let status: String
    let latencyMs: Int?
    let plan: [String: String]
    let message: String
}

struct SyncReport: Sendable {
    let curatedCount: Int
    let fancyChecked: Int
    let fancyAdded: Int
    let fancySkippedGoogle: Int
    let fancyUnreachable: Int
    let warnings: [String]
    let total: Int
}

func posixQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func appleScriptQuote(_ s: String) -> String {
    let escaped = s
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
}

func runProcess(_ executable: String, _ arguments: [String], timeout: TimeInterval = 10.0, cancelable: Bool = true) async throws -> (Int32, Data, Data) {
    if cancelable { try Task.checkCancellation() }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe

    final class State: @unchecked Sendable {
        let lock = NSLock()
        var timedOut = false
        var cancelled = false
        var done = false
    }
    let state = State()

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                state.lock.lock()
                let earlyCancel = cancelable && state.cancelled
                if earlyCancel { state.done = true }
                state.lock.unlock()
                if earlyCancel {
                    cont.resume(throwing: EngineError.cancelled("Остановлено пользователем"))
                    return
                }
                do {
                    try proc.run()
                } catch {
                    state.lock.lock(); state.done = true; state.lock.unlock()
                    cont.resume(throwing: EngineError.failure("\(executable): \(error.localizedDescription)"))
                    return
                }
                state.lock.lock()
                if cancelable && state.cancelled && proc.isRunning {
                    proc.terminate()
                }
                state.lock.unlock()

                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler {
                    state.lock.lock()
                    if !state.done && proc.isRunning {
                        state.timedOut = true
                        proc.terminate()
                    }
                    state.lock.unlock()
                }
                timer.resume()

                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                timer.cancel()

                state.lock.lock()
                state.done = true
                let wasTimedOut = state.timedOut
                let wasCancelled = state.cancelled
                state.lock.unlock()

                if wasCancelled {
                    cont.resume(throwing: EngineError.cancelled("Остановлено пользователем"))
                } else if wasTimedOut {
                    cont.resume(throwing: EngineError.failure("\(executable): таймаут"))
                } else {
                    cont.resume(returning: (proc.terminationStatus, outData, errData))
                }
            }
        }
    } onCancel: {
        guard cancelable else { return }
        state.lock.lock()
        state.cancelled = true
        if !state.done && proc.isRunning {
            proc.terminate()
        }
        state.lock.unlock()
    }
}

func curlRequest(url: String, interface: String? = nil, resolve: (String, String)? = nil, post: Bool = false, postBody: Data? = nil) async throws -> CurlReply {
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ag-dns-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let bodyFile = tmpDir.appendingPathComponent("body")

    var args = [
        "--noproxy", "*",
        "--silent", "--show-error",
        "--connect-timeout", "3",
        "--max-time", "7",
        "--max-filesize", "1048576",
        "--output", bodyFile.path,
        "--write-out", "%{http_code}\t%{remote_ip}\t%{time_total}\t%{content_type}",
        url,
    ]
    if let iface = interface, !iface.isEmpty {
        args += ["--interface", iface]
    }
    if let (host, ip) = resolve {
        args += ["--resolve", "\(host):443:\(ip)"]
    }
    if url.contains("?dns=") {
        args += ["--http2", "-H", "accept: application/dns-message"]
    }
    if let payload = postBody {
        let reqFile = tmpDir.appendingPathComponent("req.json")
        try payload.write(to: reqFile, options: .atomic)
        args += ["-H", "Content-Type: application/json", "--data-binary", "@\(reqFile.path)"]
    } else if post {
        args += ["-H", "Content-Type: application/json", "--data", "{}"]
    }

    let (status, stdout, _) = try await runProcess("/usr/bin/curl", args, timeout: 9.0)
    if status != 0 {
        throw EngineError.failure("/usr/bin/curl: exit \(status)")
    }
    let outStr = String(decoding: stdout, as: UTF8.self)
    let fields = outStr.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
    guard fields.count == 4,
          let code = Int(fields[0]),
          let elapsed = Double(fields[2]),
          let body = try? Data(contentsOf: bodyFile) else {
        throw EngineError.failure("curl: неверный результат")
    }
    return CurlReply(code: code, peer: String(fields[1]), elapsed: elapsed, contentType: String(fields[3]), body: body)
}

func parseRoute(ip: String = "default") async throws -> (interface: String, gateway: String) {
    let (status, stdout, _) = try await runProcess("/sbin/route", ["-n", "get", ip], timeout: 5.0)
    if status != 0 {
        throw EngineError.failure("Маршрут не найден")
    }
    let text = String(decoding: stdout, as: UTF8.self)
    var iface: String?
    var gw = ""
    for raw in text.split(whereSeparator: \.isNewline) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("interface:") {
            iface = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
        } else if trimmed.hasPrefix("gateway:") {
            gw = trimmed.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces)
        }
    }
    guard let foundIface = iface, !foundIface.isEmpty else {
        throw EngineError.failure("Маршрут не найден")
    }
    return (foundIface, gw)
}

func isTunnelInterface(_ name: String) -> Bool {
    ["utun", "ipsec", "ppp", "tun", "tap"].contains { name.hasPrefix($0) }
}

struct NetworkSnapshot: Equatable, Sendable {
    let mode: String
    let physical: String
    let source: String
    let defaultInterface: String
    let defaultGateway: String

    var probeInterface: String? {
        mode == "direct" ? physical : nil
    }

    static func capture(mode requestedMode: String = "auto") async throws -> NetworkSnapshot {
        let defRoute = try await parseRoute(ip: "default")
        let (nsStatus, nsOut, _) = try await runProcess("/usr/sbin/netstat", ["-rn", "-f", "inet"], timeout: 5.0)
        if nsStatus != 0 {
            throw EngineError.failure("netstat завершился с ошибкой")
        }
        let nsText = String(decoding: nsOut, as: UTF8.self)
        var physical: String?
        for line in nsText.split(whereSeparator: \.isNewline) {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if cols.first == "default", let last = cols.last {
                let candidate = String(last)
                if !isTunnelInterface(candidate) {
                    physical = candidate
                    break
                }
            }
        }
        guard let phys = physical, !isTunnelInterface(phys) else {
            throw EngineError.failure("Не найден физический интерфейс")
        }
        let (ipStatus, ipOut, _) = try await runProcess("/usr/sbin/ipconfig", ["getifaddr", phys], timeout: 5.0)
        if ipStatus != 0 {
            throw EngineError.failure("Нет локального IP на интерфейсе \(phys)")
        }
        let source = String(decoding: ipOut, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMode = requestedMode == "auto" ? (isTunnelInterface(defRoute.interface) ? "vpn" : "direct") : requestedMode
        if resolvedMode == "vpn" && !isTunnelInterface(defRoute.interface) {
            throw EngineError.failure("Режим vpn требует активного туннеля")
        }
        return NetworkSnapshot(
            mode: resolvedMode,
            physical: phys,
            source: source,
            defaultInterface: defRoute.interface,
            defaultGateway: defRoute.gateway
        )
    }

    func unchanged() async -> Bool {
        guard let current = try? await NetworkSnapshot.capture(mode: mode) else { return false }
        return current == self
    }

    func routeMatches(ip: String) async -> Bool {
        guard let r = try? await parseRoute(ip: ip) else { return false }
        return r.interface == (mode == "direct" ? physical : defaultInterface)
    }
}

actor HostResolveCache {
    private var cache: [String: Set<String>] = [:]
    private var inflight: [String: Task<Set<String>, Error>] = [:]

    func addresses(for host: String, network: NetworkSnapshot) async throws -> Set<String> {
        if let hit = cache[host] { return hit }
        if let task = inflight[host] { return try await task.value }
        let task = Task<Set<String>, Error> {
            var found = Set<String>()
            for ref in REFERENCE_PROVIDERS {
                if Task.isCancelled { throw EngineError.cancelled("Остановлено пользователем") }
                let ips = try await resolveWire(domain: host, provider: ref, network: network)
                found.formUnion(ips)
            }
            return found
        }
        inflight[host] = task
        do {
            let result = try await task.value
            inflight[host] = nil
            cache[host] = result
            return result
        } catch {
            inflight[host] = nil
            throw error
        }
    }
}

func base64URLNoPad(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func resolveWire(domain: String, provider: DNSProvider, network: NetworkSnapshot) async throws -> [String] {
    let (host, endpoint) = try dohEndpoint(provider.url)
    let ident = UInt16.random(in: 1...UInt16.max)
    let query = base64URLNoPad(buildDNSQuery(domain: domain, id: ident))
    for ip in provider.bootstrap {
        try Task.checkCancellation()
        do {
            let reply = try await curlRequest(url: "\(endpoint)?dns=\(query)", interface: network.physical, resolve: (host, ip))
            let contentType = reply.contentType.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if reply.code != 200 || contentType != "application/dns-message" {
                continue
            }
            let result = try parseDNSAnswers(data: reply.body, domain: domain, id: ident)
            if !result.isEmpty {
                return result
            }
        } catch is CancellationError {
            throw EngineError.cancelled("Остановлено пользователем")
        } catch EngineError.cancelled(let msg) {
            throw EngineError.cancelled(msg)
        } catch {
            continue
        }
    }
    return []
}

func resolveDomain(_ domain: String, provider: DNSProvider, network: NetworkSnapshot, cache: HostResolveCache? = nil) async throws -> [String] {
    let (host, _) = try dohEndpoint(provider.url)
    var addresses = provider.bootstrap
    let referenceHosts = Set(REFERENCE_PROVIDERS.compactMap { try? dohEndpoint($0.url).host })
    if !referenceHosts.contains(host) {
        let fresh: Set<String>
        if let cache = cache {
            fresh = try await cache.addresses(for: host, network: network)
        } else {
            var collected = Set<String>()
            for ref in REFERENCE_PROVIDERS {
                collected.formUnion(try await resolveWire(domain: host, provider: ref, network: network))
            }
            fresh = collected
        }
        if !fresh.isEmpty {
            let overlap = addresses.filter { fresh.contains($0) }
            let rest = fresh.subtracting(overlap).sorted()
            addresses = overlap + rest
        }
    }
    let resolvedProvider = DNSProvider(id: provider.id, url: provider.url, bootstrap: addresses, origin: provider.origin)
    return try await resolveWire(domain: domain, provider: resolvedProvider, network: network)
}

func probeEndpoint(domain: String, ip: String, network: NetworkSnapshot, stable: Bool = false) async throws -> (ok: Bool, elapsed: Double, reason: String) {
    do {
        var samples: [Double] = []
        let attempts = stable ? 3 : 1
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            let cloud = domain.contains("cloudcode-pa.")
            let path = cloud ? "/v1internal:loadCodeAssist" : "/"
            let reply = try await curlRequest(url: "https://\(domain)\(path)", interface: network.probeInterface, resolve: (domain, ip), post: cloud)
            if reply.peer != ip {
                throw EngineError.failure("peer IP отличается от кандидата")
            }
            if cloud {
                guard let obj = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any],
                      let err = obj["error"] as? [String: Any] else {
                    throw EngineError.failure("API вернул не JSON")
                }
                if reply.code != 401 || (err["status"] as? String) != "UNAUTHENTICATED" {
                    throw EngineError.failure("API HTTP \(reply.code): не ожидаемый анонимный ответ")
                }
            } else if ![200, 204, 404].contains(reply.code) {
                throw EngineError.failure("HTTP \(reply.code)")
            }
            samples.append(reply.elapsed)
            if stable && attempt != attempts - 1 {
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        if stable && domain.contains("cloudcode-pa.") {
            let largePayload = Data(("{\"padding\":\"" + String(repeating: "a", count: 65536) + "\"}").utf8)
            do {
                let largeReply = try await curlRequest(url: "https://\(domain)/v1internal:loadCodeAssist", interface: network.probeInterface, resolve: (domain, ip), post: true, postBody: largePayload)
                if largeReply.peer != ip {
                    throw EngineError.failure("peer IP отличается от кандидата")
                }
                guard let obj = try? JSONSerialization.jsonObject(with: largeReply.body) as? [String: Any],
                      let err = obj["error"] as? [String: Any],
                      largeReply.code == 401,
                      (err["status"] as? String) == "UNAUTHENTICATED" else {
                    throw EngineError.failure("API HTTP \(largeReply.code)")
                }
                samples.append(largeReply.elapsed)
            } catch is CancellationError {
                throw EngineError.cancelled("Остановлено пользователем")
            } catch EngineError.cancelled(let msg) {
                throw EngineError.cancelled(msg)
            } catch {
                throw EngineError.failure("Рвёт крупные запросы (64 КБ POST: \(error.localizedDescription))")
            }
        }
        return (true, samples.max() ?? 0, "TLS/API transport OK; генерация не проверена")
    } catch is CancellationError {
        throw EngineError.cancelled("Остановлено пользователем")
    } catch EngineError.cancelled(let msg) {
        throw EngineError.cancelled(msg)
    } catch {
        return (false, Double.infinity, error.localizedDescription)
    }
}

func loadGoogleRanges(network: NetworkSnapshot) async throws -> [IPv4CIDR] {
    let reply = try await curlRequest(url: "https://www.gstatic.com/ipranges/goog.json", interface: network.physical)
    guard reply.code == 200,
          let json = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any],
          let prefixes = json["prefixes"] as? [[String: Any]] else {
        throw EngineError.failure("Нет проверенного списка Google IP ranges")
    }
    let cidrs = prefixes.compactMap { ($0["ipv4Prefix"] as? String).flatMap(IPv4CIDR.init) }
    if cidrs.isEmpty {
        throw EngineError.failure("Нет проверенного списка Google IP ranges")
    }
    return cidrs
}

func isGoogleRangeIP(_ ip: String, ranges: [IPv4CIDR]) -> Bool {
    guard let num = parseIPv4UInt32(ip) else { return false }
    return ranges.contains { $0.contains(num) }
}

func resolveReferences(domains: [String], network: NetworkSnapshot) async throws -> [String: Set<String>] {
    var result: [String: Set<String>] = [:]
    try await withThrowingTaskGroup(of: (String, [String]).self) { group in
        for d in domains {
            for r in REFERENCE_PROVIDERS {
                group.addTask {
                    (d, try await resolveWire(domain: d, provider: r, network: network))
                }
            }
        }
        for try await (d, ips) in group {
            result[d, default: []].formUnion(ips)
        }
    }
    for d in domains where (result[d] ?? []).isEmpty {
        throw EngineError.failure("\(d): нет доверенного DNS-эталона")
    }
    return result
}

func discoverPlan(
    domains: [String] = DESKTOP_DOMAINS,
    network: NetworkSnapshot,
    providers: [DNSProvider],
    current: [String: String] = [:],
    rejected: Set<String> = [],
    log: @Sendable (String) -> Void
) async throws -> [String: String] {
    guard !providers.isEmpty else {
        throw EngineError.failure("Не выбраны DNS-провайдеры")
    }
    try Task.checkCancellation()
    let ranges = try await loadGoogleRanges(network: network)
    let cache = HostResolveCache()
    let allProviders = providers + REFERENCE_PROVIDERS
    let refIDs = Set(REFERENCE_PROVIDERS.map(\.id))

    var answers: [(domain: String, providerID: String, ips: [String])] = []
    try await withThrowingTaskGroup(of: (String, String, [String]).self) { group in
        for d in domains {
            for p in allProviders {
                group.addTask {
                    let ips = try await resolveDomain(d, provider: p, network: network, cache: cache)
                    return (d, p.id, ips)
                }
            }
        }
        for try await row in group {
            answers.append(row)
        }
    }
    try Task.checkCancellation()

    var plan: [String: String] = [:]
    for domain in domains {
        let refs = Set(answers.filter { $0.domain == domain && refIDs.contains($0.providerID) }.flatMap(\.ips))
        if refs.isEmpty {
            throw EngineError.failure("\(domain): нет доверенного DNS-эталона")
        }
        var candidateSet = Set<String>()
        for p in providers {
            let ips = answers.first(where: { $0.domain == domain && $0.providerID == p.id })?.ips ?? []
            log("\(domain) @ \(p.id): \(ips.isEmpty ? "нет ответа" : ips.joined(separator: ", "))")
            candidateSet.formUnion(ips)
        }
        let candidates = candidateSet
            .filter { !refs.contains($0) && !rejected.contains($0) && !isGoogleRangeIP($0, ranges: ranges) }
            .sorted()

        var checked: [(ip: String, ok: Bool, elapsed: Double, reason: String)] = []
        try await withThrowingTaskGroup(of: (String, Bool, Double, String).self) { group in
            for ip in candidates {
                group.addTask {
                    let res = try await probeEndpoint(domain: domain, ip: ip, network: network, stable: true)
                    return (ip, res.ok, res.elapsed, res.reason)
                }
            }
            for try await item in group {
                checked.append(item)
            }
        }
        checked.sort { $0.ip < $1.ip }
        var best: (preferPenalty: Int, elapsed: Double, ip: String)?
        for item in checked {
            log("\(domain) \(item.ip): \(item.reason)")
            if item.ok {
                let penalty = (item.ip == current[domain]) ? 0 : 1
                let cand = (penalty, item.elapsed, item.ip)
                if best == nil || (cand.0, cand.1, cand.2) < (best!.0, best!.1, best!.2) {
                    best = cand
                }
            }
        }
        guard let winner = best else {
            throw EngineError.failure("\(domain): доступных прокси нет; полный план не сформирован")
        }
        plan[domain] = winner.ip
    }
    if !(await network.unchanged()) {
        throw EngineError.failure("Сеть изменилась во время проверки")
    }
    return plan
}

func isPlanHealthy(_ pins: [String: String], domains: [String] = DESKTOP_DOMAINS, network: NetworkSnapshot) async -> Bool {
    if Set(pins.keys) != Set(domains) { return false }
    if !(await network.unchanged()) { return false }
    for ip in pins.values {
        if !(await network.routeMatches(ip: ip)) { return false }
    }
    do {
        return try await withThrowingTaskGroup(of: Bool.self) { group in
            for (domain, ip) in pins {
                group.addTask {
                    let res = try await probeEndpoint(domain: domain, ip: ip, network: network, stable: false)
                    return res.ok
                }
            }
            for try await ok in group where !ok {
                group.cancelAll()
                return false
            }
            return true
        }
    } catch {
        return false
    }
}

func probeProvider(
    _ provider: DNSProvider,
    network: NetworkSnapshot,
    domains: [String] = DESKTOP_DOMAINS,
    references: [String: Set<String>],
    ranges: [IPv4CIDR],
    cache: HostResolveCache? = nil,
    stable: Bool = false
) async throws -> ProbeResult {
    var answers: [String: [String]] = [:]
    try await withThrowingTaskGroup(of: (String, [String]).self) { group in
        for d in domains {
            group.addTask {
                (d, try await resolveDomain(d, provider: provider, network: network, cache: cache))
            }
        }
        for try await (d, ips) in group {
            answers[d] = ips
        }
    }
    var selected: [String: String] = [:]
    var latencies: [Double] = []
    var reasons: [String] = []
    var hasAnyDNS = false
    var hasGoogleOnly = false

    for domain in domains {
        try Task.checkCancellation()
        let ips = answers[domain] ?? []
        if ips.isEmpty {
            reasons.append("\(domain): DNS не ответил")
            continue
        }
        hasAnyDNS = true
        let refs = references[domain] ?? []
        let candidates = ips.filter { !refs.contains($0) && !isGoogleRangeIP($0, ranges: ranges) }.sorted()
        if candidates.isEmpty {
            hasGoogleOnly = true
            reasons.append("\(domain): вернул обычный IP Google")
            continue
        }
        var checked: [(ip: String, ok: Bool, elapsed: Double, reason: String)] = []
        try await withThrowingTaskGroup(of: (String, Bool, Double, String).self) { group in
            for ip in candidates {
                group.addTask {
                    let res = try await probeEndpoint(domain: domain, ip: ip, network: network, stable: stable)
                    return (ip, res.ok, res.elapsed, res.reason)
                }
            }
            for try await row in group {
                checked.append(row)
            }
        }
        if let best = checked.filter(\.ok).min(by: { $0.elapsed < $1.elapsed }) {
            selected[domain] = best.ip
            latencies.append(best.elapsed)
        } else {
            for item in checked {
                reasons.append("\(domain) \(item.ip): \(item.reason)")
            }
        }
    }

    if selected.count == domains.count {
        let ms = max(1, Int(((latencies.max() ?? 0.0) * 1000.0).rounded()))
        return ProbeResult(ok: true, status: "ok", latencyMs: ms, plan: selected, message: "✓ DNS / TLS / API доступны (\(ms) мс)")
    }
    let joined = reasons.joined(separator: "; ")
    if hasGoogleOnly && !joined.contains("exit ") && !joined.contains("HTTP") && !joined.contains("JSON") {
        return ProbeResult(ok: false, status: "google_only", latencyMs: nil, plan: selected, message: "⚠ Не поддерживает Antigravity (обычный IP Google)")
    }
    if !hasAnyDNS {
        return ProbeResult(ok: false, status: "no_dns", latencyMs: nil, plan: selected, message: "✕ DNS не ответил (тайм-аут или блокировка)")
    }
    if joined.contains("exit 60") {
        return ProbeResult(ok: false, status: "tls_error", latencyMs: nil, plan: selected, message: "✕ Ошибка TLS-сертификата прокси")
    }
    if joined.contains("exit 28") {
        return ProbeResult(ok: false, status: "proxy_timeout", latencyMs: nil, plan: selected, message: "✕ Прокси недоступен (тайм-аут)")
    }
    return ProbeResult(ok: false, status: "api_error", latencyMs: nil, plan: selected, message: "✕ " + (reasons.first ?? "План не прошёл проверку"))
}

// MARK: - Provider Config & Online Sync

struct SyncedEntry: Codable {
    let url: String
    let name: String
    let bootstrap: [String]
    let source: String
}

struct SyncedPayload: Codable {
    let version: Int
    let updated_at: String
    let providers: [SyncedEntry]
}

final class ProviderStore: @unchecked Sendable {
    let supportDir: URL
    let customFile: URL
    let syncedFile: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.supportDir = appSupport.appendingPathComponent("AG unlock", isDirectory: true)
        self.customFile = supportDir.appendingPathComponent("antigravity_dns.txt")
        self.syncedFile = supportDir.appendingPathComponent("synced_dns.json")
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: customFile.path) {
            try? "# Свои DoH URL: один полный https:// адрес на строку.\n".write(to: customFile, atomically: true, encoding: .utf8)
        }
    }

    func loadSynced() -> [DNSProvider] {
        guard let data = try? Data(contentsOf: syncedFile),
              let payload = try? JSONDecoder().decode(SyncedPayload.self, from: data) else {
            return []
        }
        var out: [DNSProvider] = []
        for entry in payload.providers {
            let trimmed = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let (_, canonical) = try? dohEndpoint(trimmed) else { continue }
            let bootstrap = entry.bootstrap.filter(isPublicIPv4)
            out.append(DNSProvider(id: canonical, url: canonical, bootstrap: bootstrap, origin: "synced"))
        }
        return out
    }

    func loadProviders() throws -> [DNSProvider] {
        var custom: [DNSProvider] = []
        if FileManager.default.fileExists(atPath: customFile.path) {
            let text = try String(contentsOf: customFile, encoding: .utf8)
            for (idx, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty || value.hasPrefix("#") { continue }
                guard value.hasPrefix("https://") else {
                    throw EngineError.failure("antigravity_dns.txt, строка \(idx + 1): Вставь DoH URL с https://, а не имя DoT")
                }
                let (_, url) = try dohEndpoint(value)
                custom.append(DNSProvider(id: url, url: url, bootstrap: [], origin: "custom"))
            }
        }
        var result: [DNSProvider] = []
        var seen = Set<String>()
        for p in custom + loadSynced() + BUILTIN_PROVIDERS {
            guard let (_, url) = try? dohEndpoint(p.url), !seen.contains(url) else { continue }
            seen.insert(url)
            result.append(p)
        }
        return result
    }

    func saveCustom(url raw: String, remove: Bool) throws -> [DNSProvider] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("https://") else {
            throw EngineError.failure("Добавь полный DoH URL: https://сервер/путь")
        }
        _ = try dohEndpoint(trimmed)
        let existing = (try? String(contentsOf: customFile, encoding: .utf8)) ?? ""
        var lines = existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if lines.last == "" { lines.removeLast() }
        if remove {
            lines.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }
        } else if !lines.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
            lines.append(trimmed)
        }
        let content = lines.joined(separator: "\n") + "\n"
        try atomicWriteUserFile(customFile, data: Data(content.utf8))
        return try loadProviders()
    }

    func syncOnline(includeFancy: Bool = true) async throws -> (SyncReport, [DNSProvider]) {
        let network = try await NetworkSnapshot.capture(mode: "auto")
        var warnings: [String] = []
        var entries: [SyncedEntry] = []
        var curatedOK = false

        do {
            let reply = try await curlRequest(url: CURATED_FEED_URL, interface: network.physical)
            guard reply.code == 200,
                  let obj = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any],
                  let list = obj["providers"] as? [[String: Any]] else {
                throw EngineError.failure("HTTP \(reply.code)")
            }
            var seen = Set<String>()
            for item in list {
                guard let rawUrl = (item["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let (_, url) = try? dohEndpoint(rawUrl), !seen.contains(url) else { continue }
                seen.insert(url)
                let bootstrap = ((item["bootstrap"] as? [String]) ?? []).filter(isPublicIPv4)
                let name = (item["name"] as? String) ?? url
                let source = (item["source"] as? String) ?? "curated"
                entries.append(SyncedEntry(url: url, name: name, bootstrap: bootstrap, source: source))
            }
            if entries.isEmpty { throw EngineError.failure("пустой список") }
            curatedOK = true
        } catch {
            warnings.append("Основной список из сети недоступен (\(error.localizedDescription)); использован встроенный резерв.")
            entries = BUILTIN_PROVIDERS.map {
                SyncedEntry(url: $0.url, name: $0.id, bootstrap: $0.bootstrap, source: "builtin")
            }
        }

        let curatedCount = entries.count
        var seenURLs = Set(entries.map(\.url))
        var fancyOK = false
        var fancyChecked = 0
        var fancyAdded = 0
        var fancySkippedGoogle = 0
        var fancyUnreachable = 0

        if includeFancy {
            do {
                let reply = try await curlRequest(url: FANCY_FEED_URL, interface: network.physical)
                guard reply.code == 200,
                      let list = try? JSONSerialization.jsonObject(with: reply.body) as? [[String: Any]] else {
                    throw EngineError.failure("HTTP \(reply.code)")
                }
                fancyOK = true
                var candidates: [SyncedEntry] = []
                for item in list {
                    guard let eps = item["doh_endpoints"] as? [String: Any] else { continue }
                    let name = (item["name"] as? String) ?? (item["key"] as? String) ?? ""
                    for val in eps.values {
                        guard let rawUrl = (val as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              let (_, url) = try? dohEndpoint(rawUrl),
                              !seenURLs.contains(url) else { continue }
                        seenURLs.insert(url)
                        candidates.append(SyncedEntry(url: url, name: name.isEmpty ? url : name, bootstrap: [], source: "RussiaFancyLists"))
                    }
                }
                if !candidates.isEmpty {
                    let targetDomain = DESKTOP_DOMAINS[0]
                    let ranges = try await loadGoogleRanges(network: network)
                    let refs = (try await resolveReferences(domains: [targetDomain], network: network))[targetDomain] ?? []
                    let cache = HostResolveCache()

                    enum CheckOutcome: Sendable {
                        case added(SyncedEntry)
                        case googleOnly
                        case unreachable
                    }
                    let outcomes: [CheckOutcome] = try await withThrowingTaskGroup(of: CheckOutcome.self) { group in
                        for cand in candidates {
                            group.addTask {
                                let p = DNSProvider(id: cand.url, url: cand.url, bootstrap: [], origin: "synced")
                                let ips = try await resolveDomain(targetDomain, provider: p, network: network, cache: cache)
                                if ips.isEmpty { return .unreachable }
                                let proxyIPs = ips.filter { !refs.contains($0) && !isGoogleRangeIP($0, ranges: ranges) }
                                if proxyIPs.isEmpty { return .googleOnly }
                                let (host, _) = try dohEndpoint(cand.url)
                                let fresh = (try await cache.addresses(for: host, network: network)).sorted()
                                return .added(SyncedEntry(url: cand.url, name: cand.name, bootstrap: fresh, source: "RussiaFancyLists"))
                            }
                        }
                        var collected: [CheckOutcome] = []
                        for try await item in group { collected.append(item) }
                        return collected
                    }
                    for outcome in outcomes {
                        fancyChecked += 1
                        switch outcome {
                        case .added(let item):
                            entries.append(item)
                            fancyAdded += 1
                        case .googleOnly:
                            fancySkippedGoogle += 1
                        case .unreachable:
                            fancyUnreachable += 1
                        }
                    }
                }
            } catch {
                warnings.append("RussiaFancyLists недоступен (\(error.localizedDescription)).")
            }
        }

        if !curatedOK && (!includeFancy || !fancyOK) {
            throw EngineError.failure("Не удалось загрузить списки DNS из сети")
        }

        let formatter = ISO8601DateFormatter()
        let payload = SyncedPayload(version: 1, updated_at: formatter.string(from: Date()), providers: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try atomicWriteUserFile(syncedFile, data: data)

        let report = SyncReport(
            curatedCount: curatedCount,
            fancyChecked: fancyChecked,
            fancyAdded: fancyAdded,
            fancySkippedGoogle: fancySkippedGoogle,
            fancyUnreachable: fancyUnreachable,
            warnings: warnings,
            total: entries.count
        )
        return (report, try loadProviders())
    }
}

func atomicWriteUserFile(_ url: URL, data: Data) throws {
    let dir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
    try data.write(to: tmp, options: .atomic)
    _ = chmod(tmp.path, 0o600)
    if rename(tmp.path, url.path) != 0 {
        try? FileManager.default.removeItem(at: tmp)
        throw EngineError.failure("Не удалось сохранить файл \(url.lastPathComponent)")
    }
}

// MARK: - Region Log Monitor

struct LogPollResult: Sendable {
    var regionBlocked = false
    var proxyDropped = false
    var modelOverloaded503 = false
    var quotaExhausted429 = false
    var modelAnswered = false
}

final class RegionLogMonitor {
    let path: URL
    private var dev: dev_t = 0
    private var ino: ino_t = 0
    private var hasIdentity = false
    private var offset: UInt64 = 0
    private var pending = Data()

    init(path: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Antigravity/language_server.log")) {
        self.path = path
        reset()
    }

    func reset() {
        var st = stat()
        if stat(path.path, &st) == 0 {
            dev = st.st_dev
            ino = st.st_ino
            hasIdentity = true
            offset = UInt64(max(0, st.st_size))
        } else {
            hasIdentity = false
            offset = 0
        }
        pending.removeAll()
    }

    func failed() -> Bool {
        poll().regionBlocked
    }

    func poll() -> LogPollResult {
        var result = LogPollResult()
        let fd = open(path.path, O_RDONLY)
        if fd < 0 { return result }
        defer { close(fd) }
        var st = stat()
        if fstat(fd, &st) != 0 { return result }
        let fileSize = UInt64(max(0, st.st_size))
        if !hasIdentity || st.st_dev != dev || st.st_ino != ino || fileSize < offset {
            offset = 0
            pending.removeAll()
        }
        dev = st.st_dev
        ino = st.st_ino
        hasIdentity = true
        if fileSize > offset && fileSize - offset > 1_048_576 {
            offset = fileSize - 1_048_576
            pending.removeAll()
        }
        if lseek(fd, off_t(offset), SEEK_SET) < 0 { return result }
        var chunk = Data(count: 1_048_576)
        var totalRead = 0
        while totalRead < 1_048_576 {
            let n = chunk.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: totalRead), 1_048_576 - totalRead)
            }
            if n > 0 { totalRead += n }
            else { break }
        }
        offset += UInt64(totalRead)
        var data = pending
        data.append(chunk.prefix(totalRead))
        let lines = data.split(separator: 0x0a, omittingEmptySubsequences: false)
        if let last = lines.last {
            pending = Data(last.suffix(16384))
        } else {
            pending.removeAll()
        }
        for lineData in lines.dropLast() {
            let line = String(decoding: lineData, as: UTF8.self).lowercased()
            if (line.contains("user location is not supported for the api use") && line.contains("failed_precondition")) ||
                line.contains("\"reason\": \"unsupported_location\"") {
                result.regionBlocked = true
            }
            if line.contains("stream reading error: unexpected eof") ||
                line.contains("use of closed network connection") ||
                (line.contains("streamgeneratecontent") && (line.contains("\": eof") || line.contains("unexpected eof"))) {
                result.proxyDropped = true
            }
            if line.contains("unavailable (code 503)") || line.contains("experiencing high traffic") {
                result.modelOverloaded503 = true
            }
            if line.contains("resource_exhausted (code 429)") {
                result.quotaExhausted429 = true
            }
            if line.contains("streamgeneratecontent") && line.contains("responseid:") {
                result.modelAnswered = true
            }
        }
        return result
    }
}

// MARK: - Privileged Hosts Client

struct HostsClient: Sendable {
    static func bundledHelperURL() -> URL? {
        if let url = Bundle.main.url(forResource: "ag-unlock-hosts", withExtension: nil),
           FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        if let url = Bundle.main.resourceURL?.appendingPathComponent("runtime/ag-unlock-hosts"),
           FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        return nil
    }

    static func readManagedPins() -> [String: String] {
        guard let text = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        var inside = false
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line == "# AG_UNLOCKER_HOSTS_BEGIN" {
                inside = true
            } else if line == "# AG_UNLOCKER_HOSTS_END" {
                break
            } else if inside {
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if parts.count == 2 {
                    result[String(parts[1])] = String(parts[0])
                }
            }
        }
        return result
    }

    static func readSessionToken() -> String {
        (try? String(contentsOfFile: "/etc/hosts.ag-v3.session", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func helperStatus() async -> HelperStatus {
        let bundled = bundledHelperURL() != nil
        var st = stat()
        let installed = lstat(SYSTEM_HELPER_PATH, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
        guard installed else {
            return HelperStatus(installed: false, ready: false, bundled: bundled, version: "")
        }
        if let (code, stdout, _) = try? await runProcess("/usr/bin/sudo", ["-n", SYSTEM_HELPER_PATH, "--version"], timeout: 2.0, cancelable: false),
           code == 0 {
            let ver = String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return HelperStatus(installed: true, ready: ver == EXPECTED_HELPER_VERSION, bundled: bundled, version: ver)
        }
        return HelperStatus(installed: true, ready: false, bundled: bundled, version: "")
    }

    static func runElevatedCommand(_ shellCmd: String) async throws -> String {
        let script = "do shell script \(appleScriptQuote(shellCmd)) with administrator privileges"
        let (code, stdout, stderr) = try await runProcess("/usr/bin/osascript", ["-e", script], timeout: 120.0, cancelable: false)
        if code != 0 {
            let msg = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw EngineError.failure(msg.isEmpty ? "Операция отменена" : msg)
        }
        return String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func installHelper() async throws -> HelperStatus {
        guard let src = bundledHelperURL() else {
            throw EngineError.failure("Не найден встроенный бинарник помощника")
        }
        let username = NSUserName()
        let cmd = "\(posixQuote(src.path)) install-self \(posixQuote(username))"
        _ = try await runElevatedCommand(cmd)
        return await helperStatus()
    }

    static func uninstallHelper() async throws -> HelperStatus {
        if let src = bundledHelperURL() {
            _ = try await runElevatedCommand("\(posixQuote(src.path)) uninstall-self")
        } else {
            _ = try await runElevatedCommand("rm -f /etc/sudoers.d/ag-unlock \(posixQuote(SYSTEM_HELPER_PATH))")
        }
        return await helperStatus()
    }

    @discardableResult
    static func runHelper(_ args: [String], useSudoNoPass: Bool) async throws -> String {
        if useSudoNoPass {
            let (code, stdout, stderr) = try await runProcess("/usr/bin/sudo", ["-n", SYSTEM_HELPER_PATH] + args, timeout: 15.0, cancelable: false)
            if code == 2 {
                let msg = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw EngineError.cancelled(msg.isEmpty ? "Сеанс остановлен командой recover" : msg)
            }
            if code != 0 {
                let msg = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw EngineError.failure(msg.isEmpty ? "helper: exit \(code)" : msg)
            }
            return String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let src = bundledHelperURL() else {
            throw EngineError.failure("Не найден бинарник помощника")
        }
        let cmd = ([src.path] + args).map(posixQuote).joined(separator: " ")
        return try await runElevatedCommand(cmd)
    }
}

// MARK: - GitHub Release Updater Network & Applier

func checkLatestMacRelease() async throws -> UpdateInfo? {
    guard let url = URL(string: RELEASES_API_URL) else { return nil }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
    req.setValue("AG-unlock/\(APP_VERSION)", forHTTPHeaderField: "User-Agent")
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, resp) = try await URLSession.shared.data(for: req)
    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
        throw EngineError.failure("GitHub API вернул HTTP \(http.statusCode)")
    }
    return selectMacRelease(from: data, currentVersion: APP_VERSION)
}

enum MacUpdateOutcome: Sendable {
    case restarting
    case openedDmgInFinder(URL)
}

func downloadAndApplyMacUpdate(_ info: UpdateInfo) async throws -> MacUpdateOutcome {
    guard isAllowedReleaseDownloadURL(info.assetDownloadURL),
          let dmgURL = URL(string: info.assetDownloadURL) else {
        throw EngineError.failure("Недопустимый URL обновления")
    }

    let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("ag-unlock-update-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    let localDmg = workDir.appendingPathComponent(info.assetName)

    var dmgReq = URLRequest(url: dmgURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180.0)
    dmgReq.setValue("AG-unlock/\(APP_VERSION)", forHTTPHeaderField: "User-Agent")
    let (dmgData, dmgResp) = try await URLSession.shared.data(for: dmgReq)
    if let http = dmgResp as? HTTPURLResponse, http.statusCode != 200 {
        throw EngineError.failure("Не удалось скачать обновление (HTTP \(http.statusCode))")
    }
    try dmgData.write(to: localDmg, options: .atomic)

    if let sumsStr = info.checksumsURL, isAllowedReleaseDownloadURL(sumsStr), let sumsURL = URL(string: sumsStr) {
        var sumsReq = URLRequest(url: sumsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15.0)
        sumsReq.setValue("AG-unlock/\(APP_VERSION)", forHTTPHeaderField: "User-Agent")
        let (sumsData, sumsResp) = try await URLSession.shared.data(for: sumsReq)
        if let http = sumsResp as? HTTPURLResponse, http.statusCode == 200 {
            let sumsText = String(decoding: sumsData, as: UTF8.self)
            if !verifySHA256(fileURL: localDmg, assetName: info.assetName, checksumsText: sumsText) {
                try? FileManager.default.removeItem(at: workDir)
                throw EngineError.failure("Контрольная сумма SHA-256 обновления не совпала")
            }
        }
    }

    let mountDir = workDir.appendingPathComponent("mnt")
    try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
    let (attachCode, _, attachErr) = try await runProcess(
        "/usr/bin/hdiutil",
        ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, localDmg.path],
        timeout: 30.0,
        cancelable: false
    )
    if attachCode != 0 {
        let msg = String(decoding: attachErr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw EngineError.failure(msg.isEmpty ? "Не удалось смонтировать образ обновления" : msg)
    }

    let newApp = mountDir.appendingPathComponent("AG unlock.app")
    guard FileManager.default.fileExists(atPath: newApp.path) else {
        _ = try? await runProcess("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet"], timeout: 10.0, cancelable: false)
        throw EngineError.failure("В образе обновления не найден AG unlock.app")
    }

    let targetApp = Bundle.main.bundleURL
    let parentDir = targetApp.deletingLastPathComponent()
    let canReplaceInPlace = targetApp.pathExtension == "app" &&
        FileManager.default.isWritableFile(atPath: parentDir.path) &&
        FileManager.default.isWritableFile(atPath: targetApp.path)

    if !canReplaceInPlace {
        return .openedDmgInFinder(localDmg)
    }

    let pid = ProcessInfo.processInfo.processIdentifier
    let scriptURL = workDir.appendingPathComponent("apply_update.sh")
    let script = """
    #!/bin/sh
    PID=\(pid)
    I=0
    while kill -0 "$PID" 2>/dev/null && [ "$I" -lt 60 ]; do
        sleep 0.25
        I=$((I + 1))
    done
    rm -rf \(posixQuote(targetApp.path))
    /usr/bin/ditto \(posixQuote(newApp.path)) \(posixQuote(targetApp.path))
    /usr/bin/hdiutil detach \(posixQuote(mountDir.path)) -quiet || true
    /usr/bin/open -a \(posixQuote(targetApp.path))
    rm -rf \(posixQuote(workDir.path))
    """
    try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    _ = chmod(scriptURL.path, 0o700)

    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
    launcher.arguments = [scriptURL.path]
    launcher.standardOutput = FileHandle.nullDevice
    launcher.standardError = FileHandle.nullDevice
    try launcher.run()

    return .restarting
}
