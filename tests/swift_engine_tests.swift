import Foundation
import CryptoKit

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

func makeName(_ domain: String) -> Data {
    var d = Data()
    for label in domain.split(separator: ".", omittingEmptySubsequences: false) {
        let b = Array(label.utf8)
        d.append(UInt8(b.count))
        d.append(contentsOf: b)
    }
    d.append(0)
    return d
}

func makeRecord(owner: Data = Data([0xc0, 0x0c]), kind: UInt16 = 1, rdata: Data = Data([9, 9, 9, 9])) -> Data {
    var d = Data(owner)
    d.append(UInt8(kind >> 8)); d.append(UInt8(kind & 0xff))
    d.append(0); d.append(1) // class IN
    d.append(contentsOf: [0, 0, 0, 60]) // TTL
    d.append(UInt8(rdata.count >> 8)); d.append(UInt8(rdata.count & 0xff))
    d.append(rdata)
    return d
}

func makeResponse(records: Data = Data(), count: UInt16 = 0, flags: UInt16 = 0x8180, domain: String = "daily-cloudcode-pa.googleapis.com", id: UInt16 = 123) -> Data {
    var d = Data()
    func u16(_ v: UInt16) { d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xff)) }
    u16(id); u16(flags); u16(1); u16(count); u16(0); u16(0)
    d.append(makeName(domain))
    d.append(contentsOf: [0, 1, 0, 1])
    d.append(records)
    return d
}

@main
enum SwiftEngineTestMain {
    static func main() {
        // 1. DoH endpoint validation
        do {
            let (h1, u1) = try dohEndpoint("https://api.example.ru/invite/key1")
            assertTrue(h1 == "api.example.ru" && u1 == "https://api.example.ru/invite/key1", "custom path")
            let (h2, u2) = try dohEndpoint("dns.zapret.moe")
            assertTrue(h2 == "dns.zapret.moe" && u2 == "https://dns.zapret.moe/dns-query", "short host")
            for bad in ["http://dns.example/dns-query", "https://u:p@dns.example/dns-query", "https://dns.example/dns-query?a=1", "https://dns.example:853/dns-query", "https://dns.example", "https://dns.example/a b"] {
                var threw = false
                do { _ = try dohEndpoint(bad) } catch { threw = true }
                assertTrue(threw, "should reject \(bad)")
            }
        } catch {
            assertTrue(false, "valid endpoint threw: \(error)")
        }

        // 2. Public IPv4 and CIDR
        for priv in ["10.0.0.1", "127.0.0.1", "100.64.0.1", "172.16.0.1", "192.168.1.1", "224.0.0.1", "192.0.2.1", "01.02.03.04", "::1"] {
            assertTrue(!isPublicIPv4(priv), "private IP rejected: \(priv)")
        }
        assertTrue(isPublicIPv4("185.4.64.180"), "public IP accepted")
        let cidr = IPv4CIDR("172.217.0.0/16")!
        assertTrue(cidr.contains(parseIPv4UInt32("172.217.112.4")!), "CIDR contains")
        assertTrue(!cidr.contains(parseIPv4UInt32("185.4.64.180")!), "CIDR excludes")

        // 3. DNS wire parsing
        let dom = "daily-cloudcode-pa.googleapis.com"
        let q = buildDNSQuery(domain: dom, id: 42)
        assertTrue(q.count > 12, "query built")
        do {
            let ips1 = try parseDNSAnswers(data: makeResponse(records: makeRecord(), count: 1), domain: dom, id: 123)
            assertTrue(ips1 == ["9.9.9.9"], "simple A record")

            let cnameData = makeRecord(kind: 5, rdata: makeName("proxy.test")) + makeRecord(owner: makeName("proxy.test"))
            let ips2 = try parseDNSAnswers(data: makeResponse(records: cnameData, count: 2), domain: dom, id: 123)
            assertTrue(ips2 == ["9.9.9.9"], "CNAME chain")

            let foreign = makeRecord(owner: makeName("other.test"))
            assertTrue((try parseDNSAnswers(data: makeResponse(records: foreign, count: 1), domain: dom, id: 123)).isEmpty, "ignore foreign owner")

            let privRec = makeRecord(rdata: Data([127, 0, 0, 1]))
            assertTrue((try parseDNSAnswers(data: makeResponse(records: privRec, count: 1), domain: dom, id: 123)).isEmpty, "ignore private IP")
        } catch {
            assertTrue(false, "valid wire threw: \(error)")
        }

        // Bad packets rejected
        let badPackets: [Data] = [
            Data("<html>404</html>".utf8),
            Data(),
            makeResponse(records: makeRecord(), count: 1).dropLast(),
            makeResponse(flags: 0x8183),
            makeResponse(flags: 0x0100),
            makeResponse(id: 999),
            makeResponse(domain: "other.test"),
            makeResponse(records: makeRecord(rdata: Data([1])), count: 1),
            makeResponse(records: makeRecord(), count: 1) + Data("junk".utf8),
            makeResponse(records: makeRecord(kind: 5, rdata: makeName(dom)), count: 1),
        ]
        for (idx, pkt) in badPackets.enumerated() {
            var threw = false
            do { _ = try parseDNSAnswers(data: pkt, domain: dom, id: 123) } catch { threw = true }
            assertTrue(threw, "bad packet \(idx) must throw")
        }

        // 4. Chunk-boundary marker diagnostics
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ag-swift-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let binFile = tmpDir.appendingPathComponent("bin")
        let prefix = Data(repeating: 0x41, count: (1024 * 1024) - 4)
        var payload = Data(prefix)
        payload.append(contentsOf: "ineligible".utf8)
        payload.append(contentsOf: "inexigible".utf8)
        try! payload.write(to: binFile)
        let counts = try! markerCounts(at: binFile)
        assertTrue(counts.original == 1 && counts.patched == 1, "chunk boundary marker count: \(counts)")

        let appsDir = tmpDir.appendingPathComponent("Applications")
        let missingReport = inspectAntigravityInstallation(applicationsDir: appsDir)
        assertTrue(missingReport.contains("Antigravity не найден"), "missing report text")

        let appContents = appsDir.appendingPathComponent("Antigravity.app/Contents")
        try! FileManager.default.createDirectory(at: appContents.appendingPathComponent("Resources/bin"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleShortVersionString": "2.33.0"]
        let plistData = try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try! plistData.write(to: appContents.appendingPathComponent("Info.plist"))
        try! Data("xxxineligibleyyy".utf8).write(to: appContents.appendingPathComponent("Resources/bin/language_server"))
        let unpatchedReport = inspectAntigravityInstallation(applicationsDir: appsDir)
        assertTrue(unpatchedReport.contains("Antigravity.app: 2.33.0 — маркеров патча нет."), "unpatched report: \(unpatchedReport)")

        // 5. GitHub Release Updater Core
        assertTrue(isNewerVersion("v2.1.0", than: "2.0.1"), "v2.1.0 > 2.0.1")
        assertTrue(!isNewerVersion("v2.0.1", than: "2.0.1"), "v2.0.1 == 2.0.1")
        assertTrue(isNewerVersion("mac-v2.2.0", than: "2.1.0"), "mac-v2.2.0 > 2.1.0")

        let relJSON = """
        [
          {
            "tag_name": "v9.9.9",
            "draft": true,
            "prerelease": false,
            "assets": [{ "name": "AG-unlock-9.9.9-macos-arm64.dmg", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v9.9.9/AG-unlock-9.9.9-macos-arm64.dmg" }]
          },
          {
            "tag_name": "v2.1.0",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/tag/v2.1.0",
            "assets": [
              { "name": "AG-unlock-2.1.0-macos-arm64.dmg", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v2.1.0/AG-unlock-2.1.0-macos-arm64.dmg" },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/Serufim/antigravity_dns_patcher/releases/download/v2.1.0/SHA256SUMS.txt" }
            ]
          }
        ]
        """
        let selected = selectMacRelease(from: Data(relJSON.utf8), currentVersion: "2.0.0")
        assertTrue(selected?.version == "2.1.0", "selected mac release 2.1.0")
        assertTrue(selected?.checksumsURL != nil, "checksums url present")

        let dmgFile = tmpDir.appendingPathComponent("AG-unlock-2.1.0-macos-arm64.dmg")
        try! Data("dmg-payload".utf8).write(to: dmgFile)
        let digest = SHA256.hash(data: Data("dmg-payload".utf8)).map { String(format: "%02x", $0) }.joined()
        assertTrue(verifySHA256(fileURL: dmgFile, assetName: "AG-unlock-2.1.0-macos-arm64.dmg", checksumsText: "\(digest)  AG-unlock-2.1.0-macos-arm64.dmg\n"), "sha256 matches")
        assertTrue(!verifySHA256(fileURL: dmgFile, assetName: "AG-unlock-2.1.0-macos-arm64.dmg", checksumsText: "\(String(repeating: "0", count: 64))  AG-unlock-2.1.0-macos-arm64.dmg\n"), "sha256 mismatch rejected")

        print("SWIFT_TESTS_OK")
    }
}
