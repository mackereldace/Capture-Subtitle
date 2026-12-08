// GTA6 字幕控制面板 —— 点按钮开/关识别与浮层，看电平与各库吞吐。
import SwiftUI
import AppKit

// MARK: - 路径

enum Root {
    static var url: URL = resolve()

    static func resolve() -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["GTA6_SUB_ROOT"] {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let saved = UserDefaults.standard.string(forKey: "root") {
            candidates.append(URL(fileURLWithPath: saved))
        }
        var walk = Bundle.main.bundleURL
        for _ in 0..<6 {
            walk = walk.deletingLastPathComponent()
            candidates.append(walk)
        }
        candidates.append(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("SubCap"))
        candidates.append(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Capture-Subtitle"))
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("host.py").path) }
            ?? candidates[2]
    }

    static func use(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: "root")
        Root.url = url
    }
}

func tail(_ url: URL, lines: Int = 6, limit: Int = 8192) -> String {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    let start = size > UInt64(limit) ? size - UInt64(limit) : 0
    try? handle.seek(toOffset: start)
    let data = (try? handle.readToEnd()) ?? Data()
    let text = String(data: data, encoding: .utf8) ?? ""
    return text.split(separator: "\n").suffix(lines).joined(separator: "\n")
}

let SHELL_PATH = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

func runShell(_ args: [String], env: [String: String] = [:]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = args
    process.currentDirectoryURL = Root.url
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = SHELL_PATH
    for (key, value) in env { environment[key] = value }
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return "启动失败：\(error)" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}

func hostsAlive() -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", "host.py"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
}

func hudAlive() -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", "MacOS/SubCap"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
}

// MARK: - 模型

enum SceneMode: String, CaseIterable, Identifiable {
    case all, av, npc, police
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .av: return "电台+歌"
        case .npc: return "路人"
        case .police: return "警频"
        }
    }
    /// 单进程场景（传给 start.sh 的 SCENE）
    var only: String? {
        switch self {
        case .all: return nil
        case .av: return "radio,music"
        case .npc: return "npc"
        case .police: return "police"
        }
    }
}

struct LibraryLoad: Identifiable {
    let id: String
    var hz: Double
}

@MainActor
final class Model: ObservableObject {
    @Published var running = false
    @Published var hudOn = false
    @Published var busy = false
    @Published var level: Double = -100
    @Published var stateText = "未运行"
    @Published var libs: [LibraryLoad] = []
    @Published var errorText = ""
    @Published var doctorText = ""
    @Published var logTail = ""
    @Published var showDoctor = false

    // 识别参数（重启生效）
    @Published var scene: SceneMode = .all { didSet { save() } }
    @Published var device = "自动" { didSet { save() } }
    @Published var captions = "bilingual" { didSet { save() } }
    @Published var offset = 0 { didSet { save() } }
    @Published var devices: [String] = []

    // 浮层样式（即时生效，写 hud/settings.json）
    @Published var position = 0 { didSet { writeHud() } }
    @Published var preset = 1 { didSet { writeHud() } }
    @Published var scale = 1.0 { didSet { writeHud() } }
    @Published var backdrop = 0.0 { didSet { writeHud() } }
    @Published var policeCard = true { didSet { writeHud() } }
    @Published var lyric = true { didSet { writeHud() } }
    @Published var hudVisible = true { didSet { writeHud() } }
    @Published var badge = false { didSet { writeHud() } }

    private var timer: Timer?
    private var lastCounts: [String: Int] = [:]
    private var lastStamp = Date()
    private let defaults = UserDefaults.standard

    init() {
        scene = SceneMode(rawValue: defaults.string(forKey: "panel.scene") ?? "all") ?? .all
        device = defaults.string(forKey: "panel.device") ?? "自动"
        captions = defaults.string(forKey: "panel.captions") ?? "bilingual"
        offset = defaults.integer(forKey: "panel.offset")
        loadHudSettings()
        refreshDevices()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer!, forMode: .common)
        // open(1) 启动时窗口可能落在别的 App 后面，延迟再抢一次前台
        for delay in [0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func save() {
        defaults.set(scene.rawValue, forKey: "panel.scene")
        defaults.set(device, forKey: "panel.device")
        defaults.set(captions, forKey: "panel.captions")
        defaults.set(offset, forKey: "panel.offset")
    }

    // MARK: 浮层样式文件

    var hudSettingsURL: URL { Root.url.appendingPathComponent("hud/settings.json") }

    func loadHudSettings() {
        guard let data = try? Data(contentsOf: hudSettingsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        position = root["position"] as? Int ?? 0
        preset = root["preset"] as? Int ?? 1
        scale = root["scale"] as? Double ?? 1.0
        backdrop = root["backdrop"] as? Double ?? 0.0
        policeCard = root["police"] as? Bool ?? true
        lyric = root["lyric"] as? Bool ?? true
        hudVisible = root["enabled"] as? Bool ?? true
        badge = root["badge"] as? Bool ?? false
    }

    func writeHud() {
        var payload: [String: Any] = (try? Data(contentsOf: hudSettingsURL))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        payload["preset"] = preset; payload["scale"] = scale; payload["position"] = position
        payload["backdrop"] = backdrop; payload["badge"] = badge
        payload["police"] = policeCard; payload["lyric"] = lyric; payload["enabled"] = hudVisible
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: hudSettingsURL)
        }
    }

    // MARK: 状态轮询

    func tick() {
        Task { await refresh() }
    }

    func refresh() async {
        running = hostsAlive()
        hudOn = hudAlive()
        logTail = tail(Root.url.appendingPathComponent("logs/host.log"), lines: 4)
        guard running else {
            stateText = "未运行"; libs = []; level = -100; lastCounts = [:]; return
        }
        var best = -100.0
        var counts: [String: Int] = [:]
        var states: [String] = []
        var problems: [String] = []
        for port in [8766, 8767] {
            guard let url = URL(string: "http://127.0.0.1:\(port)/state"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            best = max(best, root["level_db"] as? Double ?? -100)
            if let value = root["state"] as? String { states.append(value) }
            if let diag = root["diagnostics"] as? [String: Any] {
                for (key, value) in diag {
                    guard let row = value as? [String: Any] else { continue }
                    let name = key.replacingOccurrences(of: "_unified", with: "")
                    counts[name] = (row["processed"] as? Int ?? 0) + (counts[name] ?? 0)
                    if let message = row["error"] as? String, !message.isEmpty { problems.append("\(name): \(message)") }
                }
            }
        }
        let seconds = max(0.2, Date().timeIntervalSince(lastStamp))
        lastStamp = Date()
        libs = counts.keys.sorted().map { key in
            let delta = counts[key, default: 0] - lastCounts[key, default: 0]
            return LibraryLoad(id: key, hz: max(0, Double(delta) / seconds))
        }
        lastCounts = counts
        level = best
        stateText = states.contains("LOCKED") ? "LOCKED（出字中）" : (states.first ?? "SEARCHING")
        errorText = problems.first ?? ""
    }

    // MARK: 动作

    func refreshDevices() {
        let text = runShell(["-c", "./venv/bin/python host.py --list-devices"])
        var names: [String] = ["自动"]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            if parts.count >= 5 { names.append(String(parts[4])) }
        }
        devices = names
    }

    private var deviceArgument: [String] {
        guard device != "自动", !device.isEmpty else { return [] }
        return [device]
    }

    func start() {
        guard !busy else { return }
        busy = true
        let env = ["P_MAIN": "8766", "P_POLICE": "8767", "SCENE": scene.only ?? ""]
        let args = ["start.sh"] + deviceArgument
        Task.detached(priority: .userInitiated) {
            _ = runShell(args, env: env)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await MainActor.run { self.tick(); self.busy = false }
        }
    }

    func stop() {
        guard !busy else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            _ = runShell(["start.sh", "stop"])
            await MainActor.run { self.tick(); self.busy = false }
        }
    }

    func toggleHud() {
        if hudOn {
            _ = runShell(["hud/run.sh", "stop"])
        } else {
            var ports = "8766"
            if running && scene == .all { ports = "8766,8767" }
            _ = runShell(["hud/run.sh", "start", ports])
            writeHud()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            tick()
        }
    }

    func doctor() {
        doctorText = runShell(["start.sh", "doctor"])
        showDoctor = true
    }

    func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = Root.url
        panel.prompt = "选这个目录"
        panel.message = "选包含 host.py 与 GameSub 的项目目录"
        if panel.runModal() == .OK, let url = panel.url {
            Root.use(url)
            refreshDevices()
            tick()
        }
    }

    func openPage() { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8766/")!) }
    func openLog() {
        let url = Root.url.appendingPathComponent("logs/host.log")
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: Root.url.path)
    }
    func openData() { NSWorkspace.shared.open(Root.url.appendingPathComponent("GameSub")) }
}

// MARK: - 界面

struct MeterBar: View {
    let db: Double

    var body: some View {
        GeometryReader { geo in
            let norm = max(0, min(1, (db + 70) / 60))          // -70 dB → 0，-10 dB → 1
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.18))
                RoundedRectangle(cornerRadius: 4)
                    .fill(norm > 0.15 ? Color.green : (norm > 0.03 ? Color.yellow : Color.secondary.opacity(0.4)))
                    .frame(width: max(3, geo.size.width * norm))
            }
        }
        .frame(height: 8)
    }
}

struct ContentView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            levelRow
            Divider()
            sceneRow
            deviceRow
            Divider()
            buttons
            Divider()
            overlayControls
            recognitionControls
            if !m.logTail.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("日志尾部").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Text(m.logTail).font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(16)
        .frame(width: 540, height: 580)
        .sheet(isPresented: $m.showDoctor) {
            VStack(alignment: .leading) {
                HStack {
                    Text("体检结果").font(.headline)
                    Spacer()
                    Button("关闭") { m.showDoctor = false }
                }
                ScrollView {
                    Text(m.doctorText.isEmpty ? "（无输出）" : m.doctorText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(width: 620, height: 460)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("GTA6 本地化字幕").font(.system(size: 17, weight: .semibold))
                HStack(spacing: 6) {
                    Text(Root.url.path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    Button("选择…") { m.chooseRoot() }
                        .buttonStyle(.link).font(.system(size: 10))
                }
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(m.running ? Color.green : Color.secondary.opacity(0.5)).frame(width: 9, height: 9)
                Text(m.busy ? "处理中…" : (m.running ? m.stateText : "未运行"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(m.running ? .primary : .secondary)
            }
        }
    }

    private var levelRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(format: "%.0f dB", m.level))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(m.level > -70 ? .primary : .secondary)
                Text(m.level > -70 ? "有声音" : "没信号（游戏没开 / HDMI 静音 / 没给麦克风权限）")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
            }
            MeterBar(db: m.level)
            HStack(spacing: 10) {
                ForEach(m.libs) { lib in
                    Text("\(lib.id) \(String(format: "%.1f", lib.hz))Hz")
                        .font(.system(size: 10, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                if m.libs.isEmpty {
                    Text("各库吞吐 —").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sceneRow: some View {
        HStack {
            Text("场景").frame(width: 62, alignment: .leading).font(.system(size: 12))
            Picker("", selection: $m.scene) {
                ForEach(SceneMode.allCases) { scene in Text(scene.title).tag(scene) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var deviceRow: some View {
        HStack {
            Text("采集卡").frame(width: 62, alignment: .leading).font(.system(size: 12))
            Picker("", selection: $m.device) {
                ForEach(m.devices, id: \.self) { name in Text(name).tag(name) }
            }
            .labelsHidden()
            Button {
                m.refreshDevices()
            } label: { Image(systemName: "arrow.clockwise") }
                .help("重新枚举音频设备")
            Spacer()
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button {
                m.running ? m.stop() : m.start()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: m.running ? "stop.fill" : "play.fill")
                    Text(m.running ? "停止识别" : "开启识别").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(m.running ? .red : .accentColor)
            .disabled(m.busy)

            Button {
                m.toggleHud()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: m.hudOn ? "rectangle.slash" : "rectangle.on.rectangle")
                    Text(m.hudOn ? "收起浮层" : "显示浮层")
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
        }
    }

    private var overlayControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("浮层样式 · 即时生效").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Picker("", selection: $m.position) {
                    Text("原生下方").tag(0); Text("顶部").tag(1); Text("原生上方").tag(2)
                }
                .labelsHidden().frame(width: 200)
                Stepper(value: $m.scale, in: 0.85...1.35, step: 0.05) {
                    Text("微调 \(String(format: "%.2f", m.scale))×").font(.system(size: 12, design: .monospaced))
                }
                Spacer()
                Toggle("角标", isOn: $m.badge).toggleStyle(.checkbox)
                Toggle("警频卡", isOn: $m.policeCard).toggleStyle(.checkbox)
                Toggle("歌词", isOn: $m.lyric).toggleStyle(.checkbox)
            }
            HStack(spacing: 12) {
                Text("底衬").font(.system(size: 12))
                Slider(value: $m.backdrop, in: 0...0.6).frame(width: 150)
                Text(String(format: "%.0f%%", m.backdrop * 100))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Toggle("投影", isOn: .constant(true)).toggleStyle(.checkbox).disabled(true)
            }
            HStack(spacing: 12) {
                Text("字号档").font(.system(size: 12))
                Picker("", selection: $m.preset) {
                    Text("小 24").tag(0); Text("中 27").tag(1); Text("大 32").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 210)
                Spacer()
            }
        }
    }

    private var recognitionControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("识别参数 · 重启生效").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Picker("", selection: $m.captions) {
                    Text("双语").tag("bilingual"); Text("只中文").tag("zh"); Text("只原文").tag("source")
                }
                .labelsHidden().frame(width: 110)
                Stepper(value: $m.offset, in: -2000...2000, step: 50) {
                    Text("时延 \(m.offset > 0 ? "+" : "")\(m.offset) ms").font(.system(size: 12, design: .monospaced))
                }
                Spacer()
                Button("重启识别") {
                    m.stop()
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        m.start()
                    }
                }
                .disabled(m.busy || !m.running)
            }
            if !m.errorText.isEmpty {
                Text(m.errorText).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("状态页") { m.openPage() }
            Button("体检") { m.doctor() }
            Button("日志") { m.openLog() }
            Button("字幕库") { m.openData() }
            Spacer()
            Button("退出") { NSApp.terminate(nil) }
        }
        .font(.system(size: 11))
    }
}

@main
struct PanelApp: App {
    @StateObject private var model: Model

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        _model = StateObject(wrappedValue: MainActor.assumeIsolated { Model() })
    }

    var body: some Scene {
        Window("GTA6 字幕控制台", id: "main") {
            ContentView().environmentObject(model)
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.windows.first?.makeKeyAndOrderFront(nil)
                }
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
