import Foundation
import Darwin
import CryptoKit

struct DNSWireError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func dohEndpoint(_ rawValue: String) throws -> (host: String, url: String) {
    let url = rawValue.contains("://") ? rawValue : "https://\(rawValue)/dns-query"
    if url.unicodeScalars.contains(where: { $0.value <= 32 || CharacterSet.whitespacesAndNewlines.contains($0) }) {
        throw DNSWireError("Нужен полный DoH URL https://имя/путь без параметров, логина и нестандартного порта")
    }
    guard let comps = URLComponents(string: url),
          comps.scheme?.lowercased() == "https",
          let host = comps.host, !host.isEmpty,
          comps.user == nil, comps.password == nil,
          comps.query == nil, comps.fragment == nil,
          comps.port == nil || comps.port == 443,
          comps.path.hasPrefix("/") else {
        throw DNSWireError("Нужен полный DoH URL https://имя/путь без параметров, логина и нестандартного порта")
    }
    return (host.lowercased(), url)
}

func parseIPv4UInt32(_ value: String) -> UInt32? {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    for part in parts {
        guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        if part.count > 1 && part.first == "0" { return nil }
    }
    var addr = in_addr()
    guard inet_pton(AF_INET, value, &addr) == 1 else { return nil }
    return UInt32(bigEndian: addr.s_addr)
}

func isPublicIPv4(_ value: String) -> Bool {
    guard let ip = parseIPv4UInt32(value) else { return false }
    func ip4(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 {
        (a << 24) | (b << 16) | (c << 8) | d
    }
    func inNet(_ base: UInt32, _ prefix: UInt32) -> Bool {
        let mask: UInt32 = prefix == 0 ? 0 : ~((1 << (32 - prefix)) - 1)
        return (ip & mask) == (base & mask)
    }
    let blocked: [(UInt32, UInt32)] = [
        (ip4(0, 0, 0, 0), 8),
        (ip4(10, 0, 0, 0), 8),
        (ip4(100, 64, 0, 0), 10),
        (ip4(127, 0, 0, 0), 8),
        (ip4(169, 254, 0, 0), 16),
        (ip4(172, 16, 0, 0), 12),
        (ip4(192, 0, 0, 0), 24),
        (ip4(192, 0, 2, 0), 24),
        (ip4(192, 88, 99, 0), 24),
        (ip4(192, 168, 0, 0), 16),
        (ip4(198, 18, 0, 0), 15),
        (ip4(198, 51, 100, 0), 24),
        (ip4(203, 0, 113, 0), 24),
        (ip4(224, 0, 0, 0), 4),
        (ip4(240, 0, 0, 0), 4),
    ]
    for (base, prefix) in blocked {
        if inNet(base, prefix) { return false }
    }
    return true
}

struct IPv4CIDR: Sendable {
    let network: UInt32
    let mask: UInt32

    init?(_ cidr: String) {
        let parts = cidr.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let ip = parseIPv4UInt32(String(parts[0])),
              let prefix = UInt32(parts[1]), prefix <= 32 else {
            return nil
        }
        let m: UInt32 = prefix == 0 ? 0 : ~((1 << (32 - prefix)) - 1)
        self.mask = m
        self.network = ip & m
    }

    func contains(_ ip: UInt32) -> Bool {
        (ip & mask) == network
    }
}

func buildDNSQuery(domain: String, id: UInt16) -> Data {
    var out = Data()
    func appendU16(_ v: UInt16) {
        out.append(UInt8(v >> 8))
        out.append(UInt8(v & 0xff))
    }
    appendU16(id)
    appendU16(0x0100)
    appendU16(1)
    appendU16(0)
    appendU16(0)
    appendU16(0)
    for label in domain.split(separator: ".", omittingEmptySubsequences: false) {
        let bytes = Array(label.utf8)
        out.append(UInt8(bytes.count))
        out.append(contentsOf: bytes)
    }
    out.append(contentsOf: [0, 0, 1, 0, 1])
    return out
}

func parseDNSAnswers(data: Data, domain: String, id: UInt16) throws -> [String] {
    guard (12...65535).contains(data.count) else {
        throw DNSWireError("DNS: неверная длина")
    }
    func readU16(_ off: Int) -> UInt16 {
        (UInt16(data[off]) << 8) | UInt16(data[off + 1])
    }
    func readU32(_ off: Int) -> UInt32 {
        (UInt32(data[off]) << 24) | (UInt32(data[off + 1]) << 16) | (UInt32(data[off + 2]) << 8) | UInt32(data[off + 3])
    }
    let rid = readU16(0)
    let flags = readU16(2)
    let qd = Int(readU16(4))
    let an = Int(readU16(6))
    let ns = Int(readU16(8))
    let ar = Int(readU16(10))
    if rid != id || (flags & 0x8000) == 0 || (flags & 0x7a0f) != 0 || qd != 1 {
        throw DNSWireError("DNS: неверный ID/flags/rcode/question count")
    }

    func readName(start: Int) throws -> (String, Int) {
        var off = start
        var end: Int? = nil
        var labels: [String] = []
        var seen = Set<Int>()
        for _ in 0..<128 {
            if off >= data.count || seen.contains(off) {
                throw DNSWireError("DNS: цикл/обрезанное имя")
            }
            seen.insert(off)
            let n = Int(data[off])
            off += 1
            if n == 0 {
                return (labels.joined(separator: ".").lowercased(), end ?? off)
            }
            if (n & 0xc0) == 0xc0 {
                if off >= data.count {
                    throw DNSWireError("DNS: обрезанный указатель")
                }
                if end == nil { end = off + 1 }
                off = ((n & 63) << 8) | Int(data[off])
            } else {
                if (n & 0xc0) != 0 || n > 63 || off + n > data.count {
                    throw DNSWireError("DNS: неверная метка")
                }
                let slice = data[off..<(off + n)]
                if slice.contains(where: { $0 >= 0x80 }) {
                    throw DNSWireError("DNS: неверное имя")
                }
                labels.append(String(decoding: slice, as: UTF8.self))
                off += n
                let joinedLen = labels.reduce(0) { $0 + $1.utf8.count } + max(0, labels.count - 1)
                if joinedLen > 253 {
                    throw DNSWireError("DNS: длинное имя")
                }
            }
        }
        throw DNSWireError("DNS: слишком много указателей")
    }

    let (question, qOff) = try readName(start: 12)
    if qOff + 4 > data.count || question != domain.lowercased() || data[qOff..<(qOff + 4)] != Data([0, 1, 0, 1]) {
        throw DNSWireError("DNS: чужой вопрос")
    }
    var off = qOff + 4
    var aliases: [String: String] = [:]
    var records: [(String, String, UInt32)] = []
    let totalRRs = an + ns + ar
    for index in 0..<totalRRs {
        let (owner, nextOff) = try readName(start: off)
        off = nextOff
        if off + 10 > data.count {
            throw DNSWireError("DNS: обрезанный RR")
        }
        let kind = readU16(off)
        let cls = readU16(off + 2)
        let ttl = readU32(off + 4)
        let size = Int(readU16(off + 8))
        off += 10
        if off + size > data.count {
            throw DNSWireError("DNS: обрезанные данные RR")
        }
        if index < an && cls == 1 {
            if kind == 5 {
                let (target, stop) = try readName(start: off)
                if stop != off + size || aliases[owner] != nil {
                    throw DNSWireError("DNS: неверный CNAME")
                }
                aliases[owner] = target
            } else if kind == 1 {
                if size != 4 {
                    throw DNSWireError("DNS: неверная A-запись")
                }
                let ip = "\(data[off]).\(data[off + 1]).\(data[off + 2]).\(data[off + 3])"
                records.append((owner, ip, ttl))
            }
        }
        off += size
    }
    if off != data.count {
        throw DNSWireError("DNS: лишние данные")
    }
    var allowed = Set<String>()
    var current = domain.lowercased()
    var resolved = false
    for _ in 0..<128 {
        if allowed.contains(current) {
            throw DNSWireError("DNS: цикл CNAME")
        }
        allowed.insert(current)
        if let next = aliases[current] {
            current = next
        } else {
            resolved = true
            break
        }
    }
    if !resolved {
        throw DNSWireError("DNS: длинная цепочка CNAME")
    }
    var result = Set<String>()
    for (owner, ip, _) in records where allowed.contains(owner) && isPublicIPv4(ip) {
        result.insert(ip)
    }
    return result.sorted()
}

private func countSubdataOccurrences(in data: Data, needle: [UInt8]) -> Int {
    guard !needle.isEmpty, data.count >= needle.count else { return 0 }
    var count = 0
    var i = 0
    let limit = data.count - needle.count
    let first = needle[0]
    data.withUnsafeBytes { raw in
        guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
        while i <= limit {
            if ptr[i] == first {
                var match = true
                for j in 1..<needle.count {
                    if ptr[i + j] != needle[j] {
                        match = false
                        break
                    }
                }
                if match {
                    count += 1
                    i += needle.count
                    continue
                }
            }
            i += 1
        }
    }
    return count
}

func markerCounts(at path: URL) throws -> (original: Int, patched: Int) {
    let handle = try FileHandle(forReadingFrom: path)
    defer { try? handle.close() }
    let origNeedle = Array("ineligible".utf8)
    let patchNeedle = Array("inexigible".utf8)
    var origCount = 0
    var patchCount = 0
    var tail = Data()
    while true {
        let chunk = handle.readData(ofLength: 1024 * 1024)
        if chunk.isEmpty { break }
        var window = Data()
        window.reserveCapacity(tail.count + chunk.count)
        window.append(tail)
        window.append(chunk)
        origCount += countSubdataOccurrences(in: window, needle: origNeedle) - countSubdataOccurrences(in: tail, needle: origNeedle)
        patchCount += countSubdataOccurrences(in: window, needle: patchNeedle) - countSubdataOccurrences(in: tail, needle: patchNeedle)
        tail = window.suffix(9)
    }
    return (origCount, patchCount)
}

func inspectAntigravityInstallation(applicationsDir: URL = URL(fileURLWithPath: "/Applications")) -> String {
    var lines: [String] = []
    let targets: [(String, String)] = [
        ("Antigravity.app", "Contents/Resources/bin/language_server"),
        ("Antigravity IDE.app", "Contents/Resources/app/extensions/antigravity/bin/language_server_macos_arm"),
    ]
    for (name, relative) in targets {
        let appURL = applicationsDir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: appURL.path) else { continue }
        do {
            let plistData = try Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))
            let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
            let version = (plist?["CFBundleShortVersionString"] as? String) ?? "неизвестная версия"
            let (original, patched) = try markerCounts(at: appURL.appendingPathComponent(relative))
            let state: String
            if patched > 0 && original == 0 {
                state = "есть маркеры прежнего патча"
            } else if patched > 0 {
                state = "смешанные маркеры — состояние неизвестно"
            } else if original > 0 {
                state = "маркеров патча нет"
            } else {
                state = "сигнатура неизвестна"
            }
            lines.append("\(name): \(version) — \(state).")
        } catch {
            lines.append("\(name): не удалось проверить (\(error.localizedDescription)).")
        }
    }
    if lines.isEmpty {
        lines.append("Antigravity не найден в папке «Программы».")
    }
    lines += [
        "",
        "Что делать:",
        "1. Включи DNS, дождись применённых пинов и открой Antigravity.",
        "2. Проверь новый запрос модели в приложении.",
        "User location is not supported — серверный региональный отказ: проверь другой DNS/выход.",
        "Ineligible при входе — повод отдельно исследовать клиентскую проверку. Одних маркеров в бинарнике недостаточно.",
        "",
        "Сторонний патчер заменяет ineligible → inexigible и переподписывает приложение. Для старой IDE также меняет JS авторизации. Подтверждённая в его README macOS-проверка Desktop — до 2.19.1; это не подтверждает совместимость новых версий.",
        "Автопатч не выполняется. Файлы Antigravity и подпись не изменены.",
    ]
    return lines.joined(separator: "\n")
}

// MARK: - GitHub Release Updater Core

struct UpdateInfo: Equatable, Sendable {
    let version: String
    let tagName: String
    let releaseURL: String
    let assetName: String
    let assetDownloadURL: String
    let checksumsURL: String?
}

let ALLOWED_RELEASE_DOWNLOAD_PREFIX = "https://github.com/Serufim/antigravity_dns_patcher/releases/download/"

func parseSemVer(_ raw: String) -> (Int, Int, Int)? {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["mac-v", "win-v", "v", "V"] {
        if s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
            break
        }
    }
    if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) {
        s = String(s[..<cut])
    }
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    guard (2...4).contains(parts.count),
          let major = Int(parts[0]), major >= 0,
          let minor = Int(parts[1]), minor >= 0 else {
        return nil
    }
    var patch = 0
    if parts.count >= 3 {
        guard let p = Int(parts[2]), p >= 0 else { return nil }
        patch = p
    }
    return (major, minor, patch)
}

func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    guard let c = parseSemVer(candidate), let cur = parseSemVer(current) else {
        return false
    }
    if c.0 != cur.0 { return c.0 > cur.0 }
    if c.1 != cur.1 { return c.1 > cur.1 }
    return c.2 > cur.2
}

func isAllowedReleaseDownloadURL(_ url: String) -> Bool {
    url.lowercased().hasPrefix(ALLOWED_RELEASE_DOWNLOAD_PREFIX.lowercased())
}

func selectMacRelease(from data: Data, currentVersion: String) -> UpdateInfo? {
    guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return nil
    }
    for rel in list {
        if (rel["draft"] as? Bool) == true { continue }
        if (rel["prerelease"] as? Bool) == true { continue }
        guard let tag = rel["tag_name"] as? String,
              let parsed = parseSemVer(tag),
              isNewerVersion(tag, than: currentVersion),
              let assets = rel["assets"] as? [[String: Any]] else {
            continue
        }
        var dmgName: String?
        var dmgURL: String?
        var checksumsURL: String?
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let dl = asset["browser_download_url"] as? String,
                  isAllowedReleaseDownloadURL(dl) else {
                continue
            }
            let lower = name.lowercased()
            if lower.hasSuffix(".dmg") && (dmgURL == nil || lower.contains("macos-arm64")) {
                dmgName = name
                dmgURL = dl
            } else if name.caseInsensitiveCompare("SHA256SUMS.txt") == .orderedSame {
                checksumsURL = dl
            }
        }
        guard let chosenName = dmgName, let chosenURL = dmgURL else {
            continue
        }
        let htmlURL = (rel["html_url"] as? String) ?? "https://github.com/Serufim/antigravity_dns_patcher/releases/tag/\(tag)"
        return UpdateInfo(
            version: "\(parsed.0).\(parsed.1).\(parsed.2)",
            tagName: tag,
            releaseURL: htmlURL,
            assetName: chosenName,
            assetDownloadURL: chosenURL,
            checksumsURL: checksumsURL
        )
    }
    return nil
}

func verifySHA256(fileURL: URL, assetName: String, checksumsText: String) -> Bool {
    guard let data = try? Data(contentsOf: fileURL), !checksumsText.isEmpty else {
        return false
    }
    let digest = SHA256.hash(data: data)
    let actualHex = digest.map { String(format: "%02x", $0) }.joined()
    for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { continue }
        let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count == 2 else { continue }
        let expected = String(parts[0]).lowercased()
        var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("*") { name.removeFirst() }
        if name.caseInsensitiveCompare(assetName) == .orderedSame {
            return actualHex == expected
        }
    }
    return false
}
