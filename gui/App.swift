import SwiftUI
import AppKit
import Darwin

@MainActor
final class Model: ObservableObject {
    @Published var sources: [DNSProvider] = []
    @Published var selected = ""
    @Published var input = ""
    @Published var results: [String: String] = [:]
    @Published var checking = Set<String>()
    @Published var log = ""
    @Published var pins: [String: String] = [:]
    @Published var message = "Пины выключены"
    @Published var active = false
    @Published var stopping = false
    @Published var error = ""
    @Published var editing = false
    @Published var diagnosing = false
    @Published var report = ""
    @Published var syncing = false
    @Published var syncSummary = ""
    @Published var probingAll = false
    @Published var helperInstalled = false
    @Published var helperReady = false
    @Published var helperBundled = false
    @Published var helperBusy = false
    @Published var copiedSudo = false
    @Published var availableUpdate: UpdateInfo?
    @Published var checkingUpdate = false
    @Published var updatingApp = false
    @Published var updateStatus = ""
    @Published var modelHealthText = ""
    @Published var modelHealthIsOk = false

    private let store = ProviderStore()
    private var timer: Timer?
    private var updateTimer: Timer?
    private var watchTask: Task<Void, Never>?

    init() {
        refresh()
        refreshHelperStatus()
        pollHosts()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollHosts()
            }
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 8 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkForUpdates(manual: false)
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await self?.checkForUpdates(manual: false)
        }
    }

    deinit {
        timer?.invalidate()
        updateTimer?.invalidate()
        watchTask?.cancel()
    }

    private func appendLog(_ text: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let line = "[\(df.string(from: Date()))] \(text)\n"
        let combined = log + line
        log = combined.count > 24_000 ? String(combined.suffix(24_000)) : combined
    }

    func refresh() {
        do {
            sources = try store.loadProviders()
            if !sources.contains(where: { $0.id == selected }) {
                selected = ""
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refreshHelperStatus() {
        Task {
            let st = await HostsClient.helperStatus()
            helperInstalled = st.installed
            helperReady = st.ready
            helperBundled = st.bundled
        }
    }

    func installHelper() {
        guard !helperBusy else { return }
        helperBusy = true
        Task {
            defer { helperBusy = false }
            do {
                let st = try await HostsClient.installHelper()
                helperInstalled = st.installed
                helperReady = st.ready
                helperBundled = st.bundled
                if !st.ready {
                    error = "Помощник скопирован, но sudo -n не подтвердил запуск."
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func uninstallHelper() {
        guard !helperBusy else { return }
        helperBusy = true
        Task {
            defer { helperBusy = false }
            do {
                let st = try await HostsClient.uninstallHelper()
                helperInstalled = st.installed
                helperReady = st.ready
                helperBundled = st.bundled
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func copySudoCommand() {
        let helperPath = HostsClient.bundledHelperURL()?.path ?? "/Applications/AG unlock.app/Contents/Resources/ag-unlock-hosts"
        let cmd = "sudo \(posixQuote(helperPath)) install-self \"$USER\""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        copiedSudo = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copiedSudo = false
        }
    }

    func diagnose() {
        diagnosing = true
        Task.detached(priority: .userInitiated) {
            let text = inspectAntigravityInstallation()
            await MainActor.run {
                self.diagnosing = false
                self.report = text
            }
        }
    }

    func openAntigravity() {
        let url = URL(fileURLWithPath: "/Applications/Antigravity.app")
        guard FileManager.default.fileExists(atPath: url.path) else {
            error = "Antigravity не найден в папке «Программы»."
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, err in
            if let err = err {
                Task { @MainActor in self.error = err.localizedDescription }
            }
        }
    }

    func edit(_ remove: Bool, _ url: String) {
        editing = true
        do {
            sources = try store.saveCustom(url: url, remove: remove)
            if !remove { input = "" }
            if !sources.contains(where: { $0.id == selected }) { selected = "" }
        } catch {
            self.error = error.localizedDescription
        }
        editing = false
    }

    func check(_ source: DNSProvider) {
        checking.insert(source.id)
        results[source.id] = "Проверяем DNS, TLS и API…"
        Task {
            defer { checking.remove(source.id) }
            do {
                let network = try await NetworkSnapshot.capture(mode: "auto")
                let ranges = try await loadGoogleRanges(network: network)
                let refs = try await resolveReferences(domains: DESKTOP_DOMAINS, network: network)
                let res = try await probeProvider(source, network: network, references: refs, ranges: ranges, stable: true)
                results[source.id] = res.message
            } catch {
                results[source.id] = "✕ " + error.localizedDescription
            }
        }
    }

    func checkAll() {
        guard !probingAll, !sources.isEmpty else { return }
        probingAll = true
        let list = sources
        for source in list {
            checking.insert(source.id)
            results[source.id] = "Проверяем…"
        }
        Task {
            defer {
                probingAll = false
                for source in list { checking.remove(source.id) }
            }
            do {
                let network = try await NetworkSnapshot.capture(mode: "auto")
                let ranges = try await loadGoogleRanges(network: network)
                let refs = try await resolveReferences(domains: DESKTOP_DOMAINS, network: network)
                let cache = HostResolveCache()
                try await withThrowingTaskGroup(of: (String, String).self) { group in
                    for source in list {
                        group.addTask {
                            do {
                                let res = try await probeProvider(source, network: network, references: refs, ranges: ranges, cache: cache, stable: false)
                                return (source.id, res.message)
                            } catch {
                                return (source.id, "✕ " + error.localizedDescription)
                            }
                        }
                    }
                    for try await (id, msg) in group {
                        results[id] = msg
                    }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func syncOnline() {
        guard !syncing else { return }
        syncing = true
        syncSummary = "Обновляем и проверяем публичные DNS…"
        Task {
            defer { syncing = false }
            do {
                let (rep, updated) = try await store.syncOnline(includeFancy: true)
                sources = updated
                if !sources.contains(where: { $0.id == selected }) { selected = "" }
                var summary = "Обновлено: \(rep.total) DNS (из RussiaFancyLists +\(rep.fancyAdded), без Antigravity отсеяно \(rep.fancySkippedGoogle))"
                if !rep.warnings.isEmpty {
                    summary += " — " + rep.warnings.joined(separator: "; ")
                }
                syncSummary = summary
            } catch {
                syncSummary = ""
                self.error = error.localizedDescription
            }
        }
    }

    private func acquireWatchLock() throws -> Int32 {
        let lockPath = store.supportDir.appendingPathComponent("ag-v3.watch").path
        let fd = open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        if fd < 0 {
            throw EngineError.failure("Не удалось открыть lock сеанса")
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            throw EngineError.failure("Другой сеанс AG unlock уже запущен")
        }
        return fd
    }

    func start() {
        if active || stopping { return }
        let chosenProviders: [DNSProvider]
        if selected.isEmpty {
            chosenProviders = sources
        } else {
            chosenProviders = sources.filter { $0.id == selected }
        }
        guard !chosenProviders.isEmpty else {
            error = "Не выбраны DNS-провайдеры"
            return
        }

        active = true
        error = ""
        log = ""
        modelHealthText = ""
        modelHealthIsOk = false
        message = helperReady ? "Запуск и поиск доступного DNS…" : "Запуск — подтверди запрос macOS"

        let task = Task { @MainActor in
            var lockFd: Int32 = -1
            var token: String?
            let st = await HostsClient.helperStatus()
            let useNoPass = st.ready
            self.helperInstalled = st.installed
            self.helperReady = st.ready

            defer {
                if lockFd >= 0 { close(lockFd) }
                self.watchTask = nil
                self.active = false
                self.stopping = false
                self.pollHosts()
            }

            do {
                lockFd = try self.acquireWatchLock()
                let sessionToken = try await HostsClient.runHelper(["begin"], useSudoNoPass: useNoPass)
                token = sessionToken
                self.appendLog("DNS-провайдеры: " + chosenProviders.map(\.id).joined(separator: ", "))
                self.appendLog("Смена выхода по новым региональным отказам включена; повторяй запрос после применения нового плана.")

                let regionMonitor = RegionLogMonitor()
                if !FileManager.default.fileExists(atPath: regionMonitor.path.path) {
                    self.appendLog("Лог Antigravity пока не найден; ожидаю его появления.")
                }

                var activeNetwork: NetworkSnapshot?
                var rejected = Set<String>()
                var lastDiscovery = Date.distantPast
                var appliedAt: Date?
                var failures = 0

                while !Task.isCancelled {
                    if HostsClient.readSessionToken() != sessionToken {
                        throw EngineError.cancelled("Остановлено восстановлением")
                    }
                    do {
                        let network = try await NetworkSnapshot.capture(mode: "auto")
                        if activeNetwork != network {
                            try await HostsClient.runHelper(["clear", sessionToken], useSudoNoPass: useNoPass)
                            activeNetwork = network
                            lastDiscovery = .distantPast
                            appliedAt = nil
                            self.appendLog("Сеанс: \(network.mode); физический интерфейс \(network.physical).")
                        }
                        var currentPins = HostsClient.readManagedPins()
                        if !currentPins.isEmpty {
                            let logEvents = regionMonitor.poll()
                            if logEvents.modelAnswered {
                                self.modelHealthText = "✓ Модель ответила (генерация работает)"
                                self.modelHealthIsOk = true
                                self.appendLog("✓ Модель ответила (генерация работает).")
                            }
                            if logEvents.modelOverloaded503 {
                                self.modelHealthText = "⚠ Модель перегружена (503) — смени модель в чате"
                                self.modelHealthIsOk = false
                                self.appendLog("Запрос дошёл до Google, но модель перегружена (503) — попробуй выбрать другую модель.")
                            }
                            if logEvents.quotaExhausted429 {
                                self.modelHealthText = "⚠ Квота аккаунта исчерпана (429)"
                                self.modelHealthIsOk = false
                                self.appendLog("Запрос дошёл до Google, но исчерпана квота аккаунта (429).")
                            }
                            if let applied = appliedAt {
                                let elapsedSinceApply = Date().timeIntervalSince(applied)
                                if (logEvents.proxyDropped && elapsedSinceApply >= 5) ||
                                    (logEvents.regionBlocked && elapsedSinceApply >= 30) {
                                    rejected.formUnion(currentPins.values)
                                    try await HostsClient.runHelper(["clear", sessionToken], useSudoNoPass: useNoPass)
                                    self.appendLog(logEvents.regionBlocked
                                        ? "Новый региональный отказ в логе. Исключаю текущие адреса до конца сеанса; ищу другой выход."
                                        : "Обрыв соединения через прокси в логе. Исключаю текущие адреса до конца сеанса; ищу другой выход.")
                                    currentPins = [:]
                                }
                            }
                        }
                        if !currentPins.isEmpty, !(await isPlanHealthy(currentPins, network: network)) {
                            try await HostsClient.runHelper(["clear", sessionToken], useSudoNoPass: useNoPass)
                            self.appendLog("Недоступные пины сняты; приложение снова использует обычный DNS.")
                            currentPins = [:]
                        }
                        if !currentPins.isEmpty && Date().timeIntervalSince(lastDiscovery) < 600 {
                            self.appendLog("Текущие пины доступны. Право генерации не проверено.")
                        } else {
                            var newPlan: [String: String]?
                            do {
                                newPlan = try await discoverPlan(
                                    network: network,
                                    providers: chosenProviders,
                                    current: currentPins,
                                    rejected: rejected,
                                    log: { msg in Task { @MainActor in self.appendLog(msg) } }
                                )
                            } catch is CancellationError {
                                throw EngineError.cancelled("Остановлено пользователем")
                            } catch EngineError.cancelled(let msg) {
                                throw EngineError.cancelled(msg)
                            } catch {
                                if !currentPins.isEmpty, await isPlanHealthy(currentPins, network: network) {
                                    self.appendLog("Провайдеры недоступны; существующие пины заново проверены и пока сохранены.")
                                } else {
                                    throw error
                                }
                            }
                            if let plan = newPlan {
                                guard await isPlanHealthy(plan, network: network) else {
                                    throw EngineError.failure("План не прошёл итоговую проверку маршрута и API")
                                }
                                let pairs = plan.keys.sorted().map { "\($0)=\(plan[$0]!)" }
                                try await HostsClient.runHelper(["apply", sessionToken] + pairs, useSudoNoPass: useNoPass)
                                if plan != currentPins {
                                    appliedAt = Date()
                                    regionMonitor.reset()
                                }
                                lastDiscovery = Date()
                                let summary = plan.keys.sorted().map { "\($0) → \(plan[$0]!)" }.joined(separator: ", ")
                                self.appendLog("Применён план: \(summary)")
                                self.appendLog("Проверь запрос в Antigravity; при старых соединениях перезапусти приложение.")
                            }
                        }
                        failures = 0
                    } catch is CancellationError {
                        throw EngineError.cancelled("Остановлено пользователем")
                    } catch EngineError.cancelled(let msg) {
                        throw EngineError.cancelled(msg)
                    } catch {
                        _ = try? await HostsClient.runHelper(["clear", sessionToken], useSudoNoPass: useNoPass)
                        failures += 1
                        self.appendLog("Пины сняты/не установлены: \(error.localizedDescription)")
                    }
                    self.pollHosts()

                    let delay = min(15.0 * pow(2.0, Double(min(failures, 4))), 120.0)
                    let until = Date().addingTimeInterval(delay)
                    while Date() < until {
                        try Task.checkCancellation()
                        if HostsClient.readSessionToken() != sessionToken {
                            throw EngineError.cancelled("Остановлено восстановлением")
                        }
                        let step = min(0.25, max(0.0, until.timeIntervalSinceNow))
                        try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                    }
                }
            } catch is CancellationError {
                self.appendLog("Сеанс остановлен пользователем.")
            } catch EngineError.cancelled(let msg) {
                self.appendLog(msg)
            } catch {
                if !self.stopping {
                    self.error = error.localizedDescription
                }
                self.appendLog("ОШИБКА: \(error.localizedDescription)")
            }

            if let sessionToken = token {
                do {
                    _ = try await HostsClient.runHelper(["finish", sessionToken], useSudoNoPass: useNoPass)
                } catch {
                    self.appendLog("Не удалось снять пины: \(error.localizedDescription)")
                }
            }
            self.appendLog("Сеанс завершён; его DNS-пины сняты.")
        }
        watchTask = task
    }

    func stop(done: ((Bool) -> Void)? = nil) {
        if stopping {
            done?(false)
            return
        }
        stopping = true
        message = "Отключаем и снимаем пины…"
        let runningTask = watchTask

        Task { @MainActor in
            if let task = runningTask {
                task.cancel()
                await task.value
            }
            let remaining = HostsClient.readManagedPins()
            if !remaining.isEmpty {
                do {
                    _ = try await HostsClient.runHelper(["recover"], useSudoNoPass: helperReady)
                } catch {
                    self.stopping = false
                    self.error = error.localizedDescription
                    self.pollHosts()
                    done?(false)
                    return
                }
            }
            self.stopping = false
            self.active = false
            self.modelHealthText = ""
            self.pollHosts()
            done?(true)
        }
    }

    func checkForUpdates(manual: Bool) async {
        guard !checkingUpdate, !updatingApp else { return }
        checkingUpdate = true
        if manual { updateStatus = "Проверяем релизы на GitHub…" }
        defer { checkingUpdate = false }
        do {
            let info = try await checkLatestMacRelease()
            availableUpdate = info
            if info != nil {
                updateStatus = ""
            } else if manual {
                updateStatus = "Установлена актуальная версия (v\(APP_VERSION))."
            }
        } catch {
            if manual {
                updateStatus = ""
                self.error = "Не удалось проверить обновления: \(error.localizedDescription)"
            }
        }
    }

    func openReleasePage() {
        guard let urlStr = availableUpdate?.releaseURL, let url = URL(string: urlStr) else { return }
        NSWorkspace.shared.open(url)
    }

    func applyUpdate() {
        guard let info = availableUpdate, !updatingApp else { return }
        updatingApp = true
        Task { @MainActor in
            if active || !pins.isEmpty {
                let ok = await withCheckedContinuation { cont in
                    stop { cont.resume(returning: $0) }
                }
                if !ok {
                    updatingApp = false
                    return
                }
            }
            updateStatus = "Скачиваем и проверяем SHA-256 v\(info.version)…"
            do {
                let outcome = try await downloadAndApplyMacUpdate(info)
                switch outcome {
                case .restarting:
                    NSApp.terminate(nil)
                case .openedDmgInFinder(let dmgURL):
                    updateStatus = "DMG проверен (SHA-256 OK). Перенеси AG unlock.app в «Программы»."
                    NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
                    updatingApp = false
                }
            } catch {
                updateStatus = ""
                self.error = "Ошибка обновления: \(error.localizedDescription)"
                updatingApp = false
            }
        }
    }

    func pollHosts() {
        let current = HostsClient.readManagedPins()
        pins = current
        if stopping { return }
        if current.isEmpty {
            message = active ? "Сеанс запущен / ищем доступный DNS" : "Пины выключены"
        } else {
            message = "Пины включены: " + Set(current.values).sorted().joined(separator: ", ")
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    var model: Model?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = model, model.active else { return .terminateNow }
        model.stop { _ in sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main
struct AGApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        WindowGroup("AG unlock") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("AG unlock").font(.title.bold())
                            Text("v\(APP_VERSION)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(model.message).foregroundStyle(.secondary).textSelection(.enabled)
                        if !model.modelHealthText.isEmpty {
                            Text(model.modelHealthText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(model.modelHealthIsOk ? .green : .orange)
                        }
                        if !model.updateStatus.isEmpty {
                            Text(model.updateStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(model.checkingUpdate ? "Проверяем…" : "Проверить обновления") {
                        Task { await model.checkForUpdates(manual: true) }
                    }
                    .disabled(model.checkingUpdate || model.updatingApp)
                    Button("Включить") { model.start() }
                        .disabled(model.active || model.stopping)
                        .keyboardShortcut(.return)
                    Button("Выключить / восстановить DNS") { model.stop() }
                        .disabled(model.stopping || (!model.active && model.pins.isEmpty))
                }

                if let upd = model.availableUpdate {
                    HStack(spacing: 8) {
                        Label("Доступна версия v\(upd.version)", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button("Что нового") { model.openReleasePage() }
                            .controlSize(.small)
                        Button(model.updatingApp ? "Обновление…" : "Обновить сейчас") { model.applyUpdate() }
                            .controlSize(.small)
                            .disabled(model.updatingApp || model.stopping)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.08))
                    .cornerRadius(6)
                }

                HStack(spacing: 8) {
                    if model.helperReady {
                        Label("Режим без пароля: активен", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Spacer()
                        Button("Отключить режим без пароля") { model.uninstallHelper() }
                            .controlSize(.small)
                            .disabled(model.helperBusy || model.active || model.stopping)
                    } else if model.helperInstalled {
                        Label("Помощник без пароля требует обновления", systemImage: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Spacer()
                        Button("Обновить (1 раз)") { model.installHelper() }
                            .controlSize(.small)
                            .disabled(!model.helperBundled || model.helperBusy || model.active || model.stopping)
                        Button("Удалить") { model.uninstallHelper() }
                            .controlSize(.small)
                            .disabled(model.helperBusy || model.active || model.stopping)
                    } else {
                        Label("Режим без пароля: выключен", systemImage: "lock.shield")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                        Spacer()
                        Button(model.copiedSudo ? "Скопировано!" : "Скопировать sudo") { model.copySudoCommand() }
                            .controlSize(.small)
                        Button("Настроить без пароля (1 раз)") { model.installHelper() }
                            .controlSize(.small)
                            .disabled(!model.helperBundled || model.helperBusy || model.active || model.stopping)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(6)

                HStack {
                    Button("Открыть Antigravity") { model.openAntigravity() }
                    Button("Диагностика Antigravity") { model.diagnose() }.disabled(model.diagnosing)
                    Spacer()
                    Button(model.probingAll ? "Проверяем все…" : "Проверить все") { model.checkAll() }
                        .disabled(model.probingAll || model.sources.isEmpty)
                    Button(model.syncing ? "Обновление…" : "Обновить DNS из сети") { model.syncOnline() }
                        .disabled(model.syncing || model.active || model.stopping)
                }

                if !model.syncSummary.isEmpty {
                    Text(model.syncSummary).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }

                Picker("Источник для включения", selection: $model.selected) {
                    Text("Автоматически — все DNS").tag("")
                    ForEach(model.sources) { source in Text(source.url).tag(source.id) }
                }.disabled(model.active || model.stopping)

                HStack {
                    TextField("Полный DoH: https://сервер/dns-query/ключ", text: $model.input)
                    Button("Добавить") { model.edit(false, model.input) }
                        .disabled(model.input.isEmpty || model.active || model.stopping || model.editing)
                }

                List(model.sources) { source in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.url).textSelection(.enabled)
                            Text(model.results[source.id] ?? source.originDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Проверить") { model.check(source) }.disabled(model.checking.contains(source.id))
                        if source.custom {
                            Button("Удалить") { model.edit(true, source.url) }
                                .disabled(model.active || model.stopping || model.editing)
                        }
                    }.padding(.vertical, 4)
                }.frame(minHeight: 200)

                Text("Проверка не меняет систему. Доступность API не гарантирует ответ модели с аккаунтом.")
                    .font(.caption).foregroundStyle(.secondary)

                Text("Журнал сеанса").font(.headline)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.log.isEmpty ? "После включения здесь появится журнал." : model.log)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("log-bottom")
                        }
                    }
                    .onChange(of: model.log) { _ in
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
                .frame(height: 150).padding(8).background(Color(nsColor: .textBackgroundColor)).cornerRadius(6)
            }
            .padding(20).frame(minWidth: 880, minHeight: 700)
            .onAppear { delegate.model = model; NSApp.activate(ignoringOtherApps: true) }
            .sheet(isPresented: Binding(get: { !model.report.isEmpty }, set: { if !$0 { model.report = "" } })) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Диагностика Antigravity").font(.title2.bold())
                    ScrollView { Text(model.report).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    Button("Закрыть") { model.report = "" }
                }.padding(24).frame(width: 680, height: 500)
            }
            .alert("Antigravity DNS", isPresented: Binding(get: { !model.error.isEmpty }, set: { if !$0 { model.error = "" } })) {
                Button("OK") { model.error = "" }
            } message: { Text(model.error) }
        }
    }
}
