import Foundation
import Darwin

let HELPER_VERSION = "1"
let BEGIN_MARKER = "# AG_UNLOCKER_HOSTS_BEGIN"
let END_MARKER = "# AG_UNLOCKER_HOSTS_END"
let ALLOWED_DOMAINS: Set<String> = [
    "daily-cloudcode-pa.googleapis.com",
    "generativelanguage.googleapis.com",
    "cloudcode-pa.googleapis.com",
]

struct HelperError: Error {
    let code: Int32
    let message: String
    init(_ message: String, code: Int32 = 1) {
        self.message = message
        self.code = code
    }
}

func stderrPrint(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

func isPublicIPv4(_ value: String) -> Bool {
    // Strictly require dotted decimal without whitespace or non-ASCII characters.
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    for part in parts {
        guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return false
        }
        if part.count > 1 && part.first == "0" { return false }
    }
    var addr = in_addr()
    guard inet_pton(AF_INET, value, &addr) == 1 else { return false }
    let ip = UInt32(bigEndian: addr.s_addr)

    func inNet(_ base: UInt32, _ prefix: UInt32) -> Bool {
        let mask: UInt32 = prefix == 0 ? 0 : ~((1 << (32 - prefix)) - 1)
        return (ip & mask) == (base & mask)
    }
    func ip4(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 {
        (a << 24) | (b << 16) | (c << 8) | d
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

func checkRegularOrMissing(_ path: String, mustExist: Bool) throws -> stat? {
    var st = stat()
    if lstat(path, &st) != 0 {
        if errno == ENOENT && !mustExist {
            return nil
        }
        if errno == ENOENT && mustExist {
            throw HelperError("Файл \(path) не найден")
        }
        throw HelperError("Не удалось проверить \(path): errno \(errno)")
    }
    let kind = st.st_mode & S_IFMT
    if kind == S_IFLNK {
        throw HelperError("Отказ: \(path) является symlink")
    }
    if kind != S_IFREG {
        throw HelperError("Отказ: \(path) должен быть обычным файлом")
    }
    return st
}

func readRegularFile(_ path: String) throws -> (Data, stat) {
    guard (try checkRegularOrMissing(path, mustExist: true)) != nil else {
        throw HelperError("Файл \(path) не найден")
    }
    let fd = open(path, O_RDONLY | O_NOFOLLOW)
    if fd < 0 {
        throw HelperError("Не удалось открыть \(path): errno \(errno)")
    }
    defer { close(fd) }
    var fst = stat()
    if fstat(fd, &fst) != 0 || (fst.st_mode & S_IFMT) != S_IFREG {
        throw HelperError("Файл \(path) должен быть обычным файлом")
    }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
            result.append(buffer, count: count)
        } else if count == 0 {
            break
        } else if errno == EINTR {
            continue
        } else {
            throw HelperError("Ошибка чтения \(path): errno \(errno)")
        }
    }
    return (result, fst)
}

func atomicWrite(_ path: String, data: Data, uid: uid_t? = nil, gid: gid_t? = nil, mode: mode_t? = nil) throws {
    let url = URL(fileURLWithPath: path)
    let dir = url.deletingLastPathComponent().path
    let base = url.lastPathComponent
    let template = "\(dir)/.\(base).XXXXXX"
    var cTemplate = Array(template.utf8CString)
    let fd = mkstemp(&cTemplate)
    if fd < 0 {
        throw HelperError("Не удалось создать временный файл для \(path): errno \(errno)")
    }
    let tempPath = String(cString: cTemplate)
    var moved = false
    defer {
        if !moved {
            unlink(tempPath)
        }
    }
    do {
        var written = 0
        try data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            while written < data.count {
                let n = Darwin.write(fd, ptr.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw HelperError("Ошибка записи \(path): errno \(errno)")
                }
            }
        }
        if let uid = uid, let gid = gid {
            if fchown(fd, uid, gid) != 0 {
                throw HelperError("Не удалось установить владельца для \(path): errno \(errno)")
            }
        }
        if let mode = mode {
            if fchmod(fd, mode) != 0 {
                throw HelperError("Не удалось установить права для \(path): errno \(errno)")
            }
        }
        if fsync(fd) != 0 {
            throw HelperError("Ошибка fsync для \(path): errno \(errno)")
        }
        if close(fd) != 0 {
            throw HelperError("Ошибка закрытия файла для \(path): errno \(errno)")
        }
        if rename(tempPath, path) != 0 {
            throw HelperError("Не удалось атомарно обновить \(path): errno \(errno)")
        }
        moved = true
    } catch {
        _ = close(fd)
        throw error
    }
}

func withLock<T>(_ lockPath: String, timeout: TimeInterval = 3.0, body: () throws -> T) throws -> T {
    _ = try checkRegularOrMissing(lockPath, mustExist: false)
    let fd = open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    if fd < 0 {
        throw HelperError("Не удалось открыть lock-файл \(lockPath): errno \(errno)")
    }
    defer { close(fd) }
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            break
        }
        if errno != EWOULDBLOCK && errno != EAGAIN {
            throw HelperError("Ошибка блокировки \(lockPath): errno \(errno)")
        }
        if Date() >= deadline {
            throw HelperError("Другой процесс уже выполняет эту операцию")
        }
        usleep(50_000)
    }
    return try body()
}

func splitLinesKeepEnds(_ data: Data) -> [Data] {
    guard !data.isEmpty else { return [] }
    var lines: [Data] = []
    var start = 0
    let lf: UInt8 = 0x0a
    let cr: UInt8 = 0x0d
    var i = 0
    while i < data.count {
        let b = data[i]
        if b == lf {
            lines.append(data.subdata(in: start..<(i + 1)))
            start = i + 1
        } else if b == cr {
            if i + 1 < data.count && data[i + 1] == lf {
                lines.append(data.subdata(in: start..<(i + 2)))
                i += 1
            } else {
                lines.append(data.subdata(in: start..<(i + 1)))
            }
            start = i + 1
        }
        i += 1
    }
    if start < data.count {
        lines.append(data.subdata(in: start..<data.count))
    }
    return lines
}

func stripLineEnding(_ line: Data) -> Data {
    var end = line.count
    while end > 0 && (line[end - 1] == 0x0a || line[end - 1] == 0x0d) {
        end -= 1
    }
    return line.subdata(in: 0..<end)
}

func splitHosts(_ data: Data, strict: Bool) throws -> (Data, [String: String]) {
    let beginBytes = Data(BEGIN_MARKER.utf8)
    let endBytes = Data(END_MARKER.utf8)
    var outside = Data()
    var pins: [String: String] = [:]
    var inside = false
    var seen = false

    for line in splitLinesKeepEnds(data) {
        let marker = stripLineEnding(line)
        if marker == beginBytes {
            if inside || seen {
                throw HelperError("Повторный hosts-блок; требуется ручная проверка")
            }
            inside = true
            seen = true
        } else if marker == endBytes {
            if !inside {
                throw HelperError("Неожиданный конец hosts-блока")
            }
            inside = false
        } else if inside {
            if !strict { continue }
            let text = String(decoding: line, as: UTF8.self)
            let parts = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
            guard parts.count == 2 else {
                throw HelperError("Некорректная запись управляемого hosts-блока")
            }
            let ip = String(parts[0])
            let domain = String(parts[1])
            guard ALLOWED_DOMAINS.contains(domain), isPublicIPv4(ip), pins[domain] == nil else {
                throw HelperError("Некорректная запись управляемого hosts-блока")
            }
            pins[domain] = ip
        } else {
            outside.append(line)
        }
    }
    if inside {
        throw HelperError("Незакрытый hosts-блок")
    }
    return (outside, pins)
}

func renderHosts(_ data: Data, pins: [String: String]) throws -> Data {
    let (outside, _) = try splitHosts(data, strict: !pins.isEmpty)
    if pins.isEmpty {
        return outside
    }
    for (domain, ip) in pins {
        guard ALLOWED_DOMAINS.contains(domain), isPublicIPv4(ip) else {
            throw HelperError("Неверный DNS-план")
        }
    }
    var result = Data(outside)
    if !outside.isEmpty && outside.last != 0x0a {
        result.append(0x0a)
    }
    var block = BEGIN_MARKER + "\n"
    for domain in pins.keys.sorted() {
        block += "\(pins[domain]!) \(domain)\n"
    }
    block += END_MARKER + "\n"
    result.append(contentsOf: block.utf8)
    return result
}

func flushDNSCacheIfSystem(_ hostsPath: String) {
    guard hostsPath == "/etc/hosts" else { return }
    let cmds: [(String, [String])] = [
        ("/usr/bin/dscacheutil", ["-flushcache"]),
        ("/usr/bin/killall", ["-HUP", "mDNSResponder"]),
    ]
    for (exe, args) in cmds {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                stderrPrint("Предупреждение: не удалось сбросить DNS-кэш (\(exe): exit \(p.terminationStatus))")
            }
        } catch {
            stderrPrint("Предупреждение: не удалось сбросить DNS-кэш (\(exe))")
        }
    }
}

struct HostsManager {
    let hostsPath: String
    let lockPath: String
    let sessionPath: String
    let backupPath: String

    init(hostsPath: String) {
        self.hostsPath = URL(fileURLWithPath: hostsPath).standardizedFileURL.path
        self.lockPath = self.hostsPath + ".ag-v3.lock"
        self.sessionPath = self.hostsPath + ".ag-v3.session"
        self.backupPath = self.hostsPath + ".ag-v3.backup"
    }

    func readToken() throws -> String {
        guard (try checkRegularOrMissing(sessionPath, mustExist: false)) != nil else {
            return ""
        }
        let (data, _) = try readRegularFile(sessionPath)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func writeSession(_ token: String) throws {
        _ = try checkRegularOrMissing(sessionPath, mustExist: false)
        let uid: uid_t? = geteuid() == 0 ? 0 : nil
        let gid: gid_t? = geteuid() == 0 ? 0 : nil
        try atomicWrite(sessionPath, data: Data(token.utf8), uid: uid, gid: gid, mode: 0o644)
    }

    func writePins(_ pins: [String: String]) throws {
        let (original, info) = try readRegularFile(hostsPath)
        let changed = try renderHosts(original, pins: pins)
        if changed == original {
            return
        }
        _ = try checkRegularOrMissing(backupPath, mustExist: false)
        let (currentCheck, _) = try readRegularFile(hostsPath)
        if currentCheck != original {
            throw HelperError("Hosts изменился другим процессом")
        }
        let mode = mode_t(info.st_mode & 0o777)
        try atomicWrite(backupPath, data: original, uid: info.st_uid, gid: info.st_gid, mode: mode)
        try atomicWrite(hostsPath, data: changed, uid: info.st_uid, gid: info.st_gid, mode: mode)
        flushDNSCacheIfSystem(hostsPath)
    }

    func begin() throws -> String {
        try withLock(lockPath) {
            let token = UUID().uuidString.lowercased()
            try writeSession(token)
            try writePins([:])
            return token
        }
    }

    func apply(token: String, pins: [String: String]) throws {
        try validateTokenSyntax(token)
        try withLock(lockPath) {
            if try readToken() != token {
                throw HelperError("Сеанс остановлен командой recover", code: 2)
            }
            try writePins(pins)
        }
    }

    func clear(token: String) throws {
        try validateTokenSyntax(token)
        try withLock(lockPath) {
            if try readToken() != token {
                throw HelperError("Сеанс остановлен командой recover", code: 2)
            }
            try writePins([:])
        }
    }

    func finish(token: String) throws {
        try validateTokenSyntax(token)
        try withLock(lockPath) {
            if try readToken() == token {
                try writePins([:])
                try writeSession("")
            }
        }
    }

    func recover() throws {
        try withLock(lockPath) {
            try writeSession("")
            try writePins([:])
        }
    }
}

func validateTokenSyntax(_ token: String) throws {
    guard !token.isEmpty, UUID(uuidString: token) != nil else {
        throw HelperError("Неверный формат токена сеанса")
    }
}

let SYSTEM_HELPER_INSTALL_PATH = "/Library/PrivilegedHelperTools/local.antigravity.dns.hosts"
let SYSTEM_SUDOERS_PATH = "/etc/sudoers.d/ag-unlock"

func isValidUsername(_ username: String) -> Bool {
    guard !username.isEmpty, username.count <= 64, username != ".", username != "..", !username.hasPrefix("-") else {
        return false
    }
    return username.unicodeScalars.allSatisfy { s in
        (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || (s >= "0" && s <= "9") || s == "." || s == "_" || s == "-"
    }
}

func joinRoot(_ root: String, _ relative: String) -> String {
    let cleanRel = relative.hasPrefix("/") ? String(relative.dropFirst()) : relative
    if root == "/" {
        return "/" + cleanRel
    }
    return URL(fileURLWithPath: root).appendingPathComponent(cleanRel).path
}

func installSelf(username: String, installRoot: String) throws {
    if installRoot == "/" && geteuid() != 0 {
        throw HelperError("install-self требует прав root")
    }
    guard isValidUsername(username) else {
        throw HelperError("Недопустимое имя пользователя macOS")
    }
    if installRoot == "/" && getpwnam(username) == nil {
        throw HelperError("Пользователь \(username) не найден в системе")
    }
    let selfPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let selfURL = URL(fileURLWithPath: selfPath).standardizedFileURL
    let (binaryData, _) = try readRegularFile(selfURL.path)

    let helperDst = joinRoot(installRoot, SYSTEM_HELPER_INSTALL_PATH)
    let sudoersDst = joinRoot(installRoot, SYSTEM_SUDOERS_PATH)
    let helperDir = URL(fileURLWithPath: helperDst).deletingLastPathComponent().path
    let sudoersDir = URL(fileURLWithPath: sudoersDst).deletingLastPathComponent().path

    try FileManager.default.createDirectory(atPath: helperDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: sudoersDir, withIntermediateDirectories: true)

    _ = try checkRegularOrMissing(helperDst, mustExist: false)
    _ = try checkRegularOrMissing(sudoersDst, mustExist: false)

    let rootUid: uid_t? = geteuid() == 0 ? 0 : nil
    let wheelGid: gid_t? = geteuid() == 0 ? 0 : nil
    try atomicWrite(helperDst, data: binaryData, uid: rootUid, gid: wheelGid, mode: 0o755)

    let sudoersContent = "\(username) ALL=(root) NOPASSWD: \(SYSTEM_HELPER_INSTALL_PATH)\n"
    let checkPath = "\(sudoersDir)/.ag-unlock.check.\(ProcessInfo.processInfo.processIdentifier)"
    _ = unlink(checkPath)
    try atomicWrite(checkPath, data: Data(sudoersContent.utf8), uid: rootUid, gid: wheelGid, mode: 0o440)

    let visudo = Process()
    visudo.executableURL = URL(fileURLWithPath: "/usr/sbin/visudo")
    visudo.arguments = ["-cf", checkPath]
    let visudoErr = Pipe()
    visudo.standardOutput = FileHandle.nullDevice
    visudo.standardError = visudoErr
    do {
        try visudo.run()
        visudo.waitUntilExit()
    } catch {
        _ = unlink(checkPath)
        throw HelperError("Не удалось запустить /usr/sbin/visudo")
    }
    if visudo.terminationStatus != 0 {
        let msg = String(data: visudoErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _ = unlink(checkPath)
        throw HelperError(msg.isEmpty ? "Проверка visudo не прошла" : "visudo: \(msg)")
    }
    if rename(checkPath, sudoersDst) != 0 {
        let err = errno
        _ = unlink(checkPath)
        throw HelperError("Не удалось установить правило sudoers: errno \(err)")
    }
}

func uninstallSelf(installRoot: String) throws {
    if installRoot == "/" && geteuid() != 0 {
        throw HelperError("uninstall-self требует прав root")
    }
    for rel in [SYSTEM_SUDOERS_PATH, SYSTEM_HELPER_INSTALL_PATH] {
        let target = joinRoot(installRoot, rel)
        if unlink(target) != 0 && errno != ENOENT {
            throw HelperError("Не удалось удалить \(target): errno \(errno)")
        }
    }
}

func runCLI() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args == ["--version"] {
        print(HELPER_VERSION)
        return
    }
    var hostsPath = "/etc/hosts"
    var installRoot = "/"
    while args.count >= 2 && (args[0] == "--hosts" || args[0] == "--install-root") {
        if geteuid() == 0 {
            throw HelperError("Флаг \(args[0]) запрещён при запуске от root")
        }
        if args[0] == "--hosts" {
            hostsPath = args[1]
        } else {
            installRoot = URL(fileURLWithPath: args[1]).standardizedFileURL.path
        }
        args = Array(args.dropFirst(2))
    }
    if args.contains("--hosts") || args.contains("--install-root") {
        throw HelperError("Неверное использование флага пути")
    }

    guard let command = args.first else {
        throw HelperError("Укажи команду: --version | begin | apply | clear | finish | recover | install-self | uninstall-self")
    }
    if command == "install-self" {
        guard args.count == 2 else { throw HelperError("Использование: install-self <username>") }
        try installSelf(username: args[1], installRoot: installRoot)
        return
    }
    if command == "uninstall-self" {
        guard args.count == 1 else { throw HelperError("uninstall-self не принимает аргументов") }
        try uninstallSelf(installRoot: installRoot)
        return
    }
    let manager = HostsManager(hostsPath: hostsPath)
    switch command {
    case "begin":
        guard args.count == 1 else { throw HelperError("begin не принимает аргументов") }
        print(try manager.begin())
    case "apply":
        guard args.count >= 3 else { throw HelperError("Использование: apply <token> <domain>=<ip> ...") }
        let token = args[1]
        var pins: [String: String] = [:]
        for pair in args.dropFirst(2) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw HelperError("Ожидался формат domain=ip: \(pair)") }
            let domain = String(parts[0])
            let ip = String(parts[1])
            guard ALLOWED_DOMAINS.contains(domain) else {
                throw HelperError("Домен не разрешён: \(domain)")
            }
            guard isPublicIPv4(ip) else {
                throw HelperError("Недопустимый IP для пина: \(ip)")
            }
            if pins[domain] != nil {
                throw HelperError("Повторный домен в плане: \(domain)")
            }
            pins[domain] = ip
        }
        try manager.apply(token: token, pins: pins)
    case "clear":
        guard args.count == 2 else { throw HelperError("Использование: clear <token>") }
        try manager.clear(token: args[1])
    case "finish":
        guard args.count == 2 else { throw HelperError("Использование: finish <token>") }
        try manager.finish(token: args[1])
    case "recover":
        guard args.count == 1 else { throw HelperError("recover не принимает аргументов") }
        try manager.recover()
    default:
        throw HelperError("Неизвестная команда: \(command)")
    }
}

do {
    try runCLI()
} catch let err as HelperError {
    stderrPrint(err.message)
    exit(err.code)
} catch {
    stderrPrint("Неожиданная ошибка: \(error.localizedDescription)")
    exit(1)
}
