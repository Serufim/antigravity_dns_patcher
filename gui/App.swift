import SwiftUI
import AppKit

struct Source: Identifiable, Decodable, Equatable {
    let id: String
    let url: String
    let custom: Bool
}

final class Model: ObservableObject {
    @Published var sources: [Source] = []
    @Published var selected = ""
    @Published var input = ""
    @Published var results: [String: String] = [:]
    @Published var checking = Set<String>()
    @Published var log = ""
    @Published var message = "Выключено"
    @Published var active = false
    @Published var stopping = false
    @Published var error = ""
    @Published var editing = false
    @Published var diagnosing = false
    @Published var report = ""
    private var polling = false
    private var timer: Timer?
    private var logfile: URL
    let root: URL
    let python: String

    init() {
        let resources = Bundle.main.resourceURL!
        root = URL(fileURLWithPath: (try? String(contentsOf: resources.appendingPathComponent("project.txt"), encoding: .utf8)) ?? "")
        python = ((try? String(contentsOf: resources.appendingPathComponent("python.txt"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        logfile = FileManager.default.temporaryDirectory.appendingPathComponent("ag-gui-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logfile.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
        poll()
    }

    func call(_ args: [String], done: @escaping (Result<Any, Error>) -> Void) {
        let executable = python
        let bridge = root.appendingPathComponent("gui/bridge.py").path
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            let bundled = Bundle.main.resourceURL!.appendingPathComponent("runtime/ag-bridge")
            if FileManager.default.isExecutableFile(atPath: bundled.path) {
                process.executableURL = bundled
                process.arguments = args
            } else {
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = [bridge] + args
            }
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NSError(domain: "GUI", code: 1) }
                if envelope["ok"] as? Bool != true {
                    throw NSError(domain: "GUI", code: 1, userInfo: [NSLocalizedDescriptionKey: envelope["error"] as? String ?? "Ошибка"])
                }
                let value = envelope["data"] ?? NSNull()
                DispatchQueue.main.async { done(.success(value)) }
            } catch {
                DispatchQueue.main.async { done(.failure(error)) }
            }
        }
    }
    func diagnose() {
        diagnosing = true
        call(["diagnose"]) { result in
            self.diagnosing = false
            switch result {
            case .success(let value): self.report = (value as? [String: Any])?["report"] as? String ?? "Нет данных"
            case .failure(let e): self.error = e.localizedDescription
            }
        }
    }
    func openAntigravity() {
        let url = URL(fileURLWithPath: "/Applications/Antigravity.app")
        guard FileManager.default.fileExists(atPath: url.path) else {
            error = "Antigravity не найден в папке «Программы»."
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error = error { DispatchQueue.main.async { self.error = error.localizedDescription } }
        }
    }
    func refresh() {
        call(["list"]) { result in
            do {
                let value = try result.get()
                self.sources = try JSONDecoder().decode([Source].self, from: JSONSerialization.data(withJSONObject: value))
                if !self.sources.contains(where: { $0.id == self.selected }) { self.selected = "" }
            } catch { self.error = error.localizedDescription }
        }
    }
    func edit(_ action: String, _ url: String) {
        editing = true
        call([action, url]) { result in
            self.editing = false
            switch result {
            case .success: self.input = ""; self.refresh()
            case .failure(let e): self.error = e.localizedDescription
            }
        }
    }
    func check(_ source: Source) {
        checking.insert(source.id)
        results[source.id] = "Проверяем DNS, TLS и API…"
        call(["probe", source.id]) { result in
            self.checking.remove(source.id)
            switch result {
            case .success: self.results[source.id] = "✓ DNS / TLS / API доступны"
            case .failure(let e): self.results[source.id] = "✕ " + e.localizedDescription
            }
        }
    }
    func start() {
        active = true
        message = "Запуск — подтверди запрос macOS"
        try? Data().write(to: logfile)
        call(["start", selected, logfile.path]) { result in
            self.active = false
            switch result {
            case .failure(let e): self.error = e.localizedDescription
            case .success: break
            }
            self.poll()
        }
    }
    func stop(done: ((Bool) -> Void)? = nil) {
        stopping = true
        call(["stop"]) { result in
            self.stopping = false
            switch result {
            case .success: self.message = "Пины сняты"; done?(true)
            case .failure(let e): self.error = e.localizedDescription; done?(false)
            }
            self.poll()
        }
    }
    func poll() {
        if polling { return }
        polling = true
        if let text = try? String(contentsOf: logfile, encoding: .utf8) { log = String(text.suffix(24000)) }
        call(["status"]) { result in
            self.polling = false
            switch result {
            case .success(let value):
                let pins = (value as? [String: Any])?["pins"] as? [String: String] ?? [:]
                self.message = pins.isEmpty ? (self.active ? "Сеанс запущен / ищем доступный DNS" : "Пины выключены") : "Пины включены: " + Set(pins.values).sorted().joined(separator: ", ")
            case .failure(let e): self.message = "Статус недоступен: " + e.localizedDescription
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    var model: Model?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = model, model.active else { return .terminateNow }
        if model.log.isEmpty {
            model.error = "Дождись запуска или отмени системный запрос пароля, затем закрой окно ещё раз."
            return .terminateCancel
        }
        model.stop { success in sender.reply(toApplicationShouldTerminate: success) }
        return .terminateLater
    }
}

@main
struct AGApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup("AG unlock") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("AG unlock").font(.title.bold())
                        Text(model.message).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Button("Включить") { model.start() }.disabled(model.active || model.stopping).keyboardShortcut(.return)
                    Button("Выключить / восстановить DNS") { model.stop() }.disabled(model.stopping || (model.active && model.log.isEmpty))
                }
                HStack {
                    Button("Открыть Antigravity") { model.openAntigravity() }
                    Button("Диагностика Antigravity") { model.diagnose() }.disabled(model.diagnosing)
                    Text("После применения DNS проверь новый запрос модели.").font(.caption).foregroundStyle(.secondary)
                }
                Picker("Источник для включения", selection: $model.selected) {
                    Text("Автоматически — все DNS").tag("")
                    ForEach(model.sources) { source in Text(source.url).tag(source.id) }
                }.disabled(model.active)
                HStack {
                    TextField("Полный DoH: https://сервер/dns-query/ключ", text: $model.input)
                    Button("Добавить") { model.edit("add", model.input) }.disabled(model.input.isEmpty || model.active || model.editing)
                    Button("Обновить список") { model.refresh() }.disabled(model.editing)
                }
                List(model.sources) { source in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.url).textSelection(.enabled)
                            Text(model.results[source.id] ?? (source.custom ? "Свой DNS" : "Встроенный резерв")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Проверить") { model.check(source) }.disabled(model.checking.contains(source.id))
                        if source.custom {
                            Button("Удалить") { model.edit("remove", source.url) }.disabled(model.active || model.editing)
                        }
                    }.padding(.vertical, 4)
                }.frame(minHeight: 200)
                Text("Проверка не меняет систему. Доступность API не гарантирует ответ модели с аккаунтом. Для включения и выключения macOS запросит пароль.").font(.caption).foregroundStyle(.secondary)
                Text("Журнал сеанса").font(.headline)
                ScrollView {
                    Text(model.log.isEmpty ? "После включения здесь появится журнал." : model.log)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 160).padding(8).background(Color(nsColor: .textBackgroundColor)).cornerRadius(6)
            }
            .padding(20).frame(minWidth: 850, minHeight: 650)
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
