// GTA6SubHUD —— 屏幕最上层透明字幕浮层（点击穿透），带设置面板。
// 排版照搬上游 Veyra GameSub：Source Han Sans SC / Roboto Condensed、1920×1080 设计画布、
// [24,27,32] 字号档、#FAFAFA/#E5E5E5/#141418、按带宽自动缩字号 + 省略号。
// 我们只负责：把文本按自己的「弹幕类型」映射进来（兼容直播），以及这层独立浮层的窗口与设置（兼容采集卡）。
import Cocoa
import CoreText
import AVFoundation
import SwiftUI

let PORT_ARG = CommandLine.arguments.dropFirst().first {
    !$0.hasPrefix("-") && $0.allSatisfy { $0.isNumber || $0 == "," }
} ?? "8766"
let PORTS = PORT_ARG.split(separator: ",")
    .map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
let STATES = PORTS.map { URL(string: "http://127.0.0.1:\($0)/state")! }
let ENV = ProcessInfo.processInfo.environment
let DBG = ENV["DEBUG"] == "1"

// MARK: - 字体

enum Typeface {
    static private(set) var han = "PingFang SC"
    static private(set) var hanMedium = "PingFang SC"
    static private(set) var latin = "Helvetica Neue"
    static private(set) var latinItalic = "Helvetica Neue"
    static private(set) var latinMedium = "Helvetica Neue"
    static private(set) var loaded = false
    /// 用户在设置里指定的字体族；空串 = 自动（思源黑体 / Roboto Condensed）
    static var hanOverride = ""
    static var latinOverride = ""

    static func fontInFamily(_ family: String, size: CGFloat) -> NSFont? {
        if let f = NSFont(name: family, size: size) { return f }
        if let members = NSFontManager.shared.availableMembers(ofFontFamily: family),
           let ps = members.first?[0] as? String {
            return NSFont(name: ps, size: size)
        }
        return nil
    }

    /// 注册目录里所有 .otf/.ttf（不再写死文件名），返回本次注册成功的个数
    @discardableResult
    static func register(folder: URL) -> Int {
        var count = 0
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for url in files where ["otf", "ttf", "ttc"].contains(url.pathExtension.lowercased()) {
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) { count += 1 }
        }
        refreshNames()
        return count
    }

    static func refreshNames() {
        if NSFont(name: "SourceHanSansSC-Regular", size: 12) != nil { han = "SourceHanSansSC-Regular"; loaded = true }
        if NSFont(name: "SourceHanSansSC-Medium", size: 12) != nil { hanMedium = "SourceHanSansSC-Medium" }
        if NSFont(name: "RobotoCondensed-Regular", size: 12) != nil { latin = "RobotoCondensed-Regular" }
        if NSFont(name: "RobotoCondensed-Italic", size: 12) != nil { latinItalic = "RobotoCondensed-Italic" }
        if NSFont(name: "RobotoCondensed-Medium", size: 12) != nil { latinMedium = "RobotoCondensed-Medium" }
    }

    /// 包里自带一份、识别库目录里还能再补：两处都注册
    static var directories: [URL] {
        var dirs: [URL] = []
        if let res = Bundle.main.resourceURL { dirs.append(res.appendingPathComponent("fonts")) }
        dirs.append(OverlaySettings.dataRoot.appendingPathComponent("fonts"))
        return dirs
    }

    @discardableResult
    static func registerAll() -> Int {
        var total = 0
        for dir in directories { total += register(folder: dir) }
        return total
    }

    static func fontFiles() -> [String] {
        var names: [String] = []
        for dir in directories {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            names += files.filter { ["otf", "ttf", "ttc"].contains($0.pathExtension.lowercased()) }
                          .map { $0.lastPathComponent }
        }
        return names
    }

    static func hasHan(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }
    }

    static func font(_ text: String, size: CGFloat, medium: Bool = false, italic: Bool = false,
                     system: Bool = false) -> NSFont {
        // 用户明确选了字体就以他为准；没选才看「使用系统字体」开关
        if hasHan(text), !hanOverride.isEmpty,
           let custom = fontInFamily(hanOverride, size: size) { return custom }
        if !hasHan(text), !latinOverride.isEmpty,
           let custom = fontInFamily(latinOverride, size: size) { return custom }
        if system { return .systemFont(ofSize: size, weight: medium ? .medium : .regular) }
        let name: String
        if hasHan(text) {
            name = medium ? hanMedium : han
        } else {
            name = italic ? latinItalic : (medium ? latinMedium : latin)
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: medium ? .medium : .regular)
    }
}

// MARK: - 设置（与控制台共用 hud/settings.json）

final class OverlaySettings {
    static let shared = OverlaySettings()

    // 上游对齐项
    var preset = 1            // 0 小 / 1 中 / 2 大
    var position = 0          // 0 原生下方 / 1 顶部 / 2 原生上方
    var autoFit = true        // 按带宽自动缩字号 + 省略号
    var strokeScale = 1.0     // 描边粗细倍率（1.0 ≈ 上游 1px）
    var lineGap = 3.0         // 中英行间距（设计像素）
    var maxPrimaryLines = 2   // 主行最多几行

    // 我们自己的浮层参数
    var scale = 1.0
    var opacity = 1.0
    var backdrop = 0.0
    var badge = false
    var capDX = 0.0
    var capDY = 0.0
    var lyrDX = 0.0
    var lyrDY = 0.0
    var polDX = 0.0
    var polDY = 0.0
    var editMode = false
    var systemFont = false
    var debugLog = false        // 调试日志：默认关，用户侧不写任何日志
    var hanFamily = ""          // 中文字体族；空 = 思源黑体
    var latinFamily = ""        // 英文字体族；空 = Roboto Condensed
    var testCard = false
    var screenIndex = -1        // -1 = 所有屏幕，其余为 NSScreen.screens 下标

    // 分通道
    var police = true
    var policeScale = 1.0
    var policeMode = 1             // 0=简洁播报（只字幕） 1=详细信息（含情报卡）
    var deviceIndex = -1           // -1 = 交给宿主自己挑；>=0 = 用户指定
    var acceptedNotice = 0          // 首次启动声明确认标记（1=已确认）
    var policeStyle = 0        // 0 战术框 / 1 方格 / 2 清单
    var lyric = true
    var lyricScale = 1.0
    var lyricSide = 0         // 0 右 / 1 左
    var enabled = true

    private var stamp: Date?

    static var bundled: Bool {
        guard let res = Bundle.main.resourceURL else { return false }
        return FileManager.default.fileExists(atPath: res.appendingPathComponent("host/SubCapHost").path)
    }

    static var support: URL {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("SubCap")
        let legacy = base.appendingPathComponent("GTA6Sub")
        if !FileManager.default.fileExists(atPath: dir.path),
           FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: dir)      // 旧版本配置/库自动迁移
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var configFile: URL { support.appendingPathComponent("config.json") }

    static var dataRoot: URL {
        if let raw = try? Data(contentsOf: configFile),
           let doc = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let path = doc["dataRoot"] as? String, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return support
    }

    static func setDataRoot(_ url: URL) {
        let doc: [String: Any] = ["dataRoot": url.path]
        if let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted]) {
            try? data.write(to: configFile)
        }
    }

    static var root: URL {
        if let root = ProcessInfo.processInfo.environment["GTA6_SUB_ROOT"] { return URL(fileURLWithPath: root) }
        if bundled { return dataRoot }
        var url = Bundle.main.bundleURL
        if url.pathExtension == "app" {
            url = url.deletingLastPathComponent().deletingLastPathComponent()
        } else {
            url = url.deletingLastPathComponent()
        }
        return url
    }
    static var file: URL {
        bundled ? support.appendingPathComponent("settings.json")
                : root.appendingPathComponent("settings.json")
    }
    static var fonts: URL {
        if bundled, let res = Bundle.main.resourceURL, FileManager.default.fileExists(
            atPath: res.appendingPathComponent("fonts/SourceHanSansSC-Regular.otf").path) {
            return res.appendingPathComponent("fonts")
        }
        return root.appendingPathComponent("fonts")
    }

    func document() -> [String: Any] {
        (try? Data(contentsOf: Self.file)).flatMap {
            (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
        } ?? [:]
    }

    func load(force: Bool = false) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: Self.file.path)
        let modified = attrs?[.modificationDate] as? Date
        if !force, let modified, modified == stamp { return }
        stamp = modified
        let root = document()
        guard !root.isEmpty else { return }
        if let v = root["preset"] as? Int { preset = min(2, max(0, v)) }
        if let v = root["position"] as? Int { position = ((v % 3) + 3) % 3 }
        if let v = root["autoFit"] as? Bool { autoFit = v }
        if let v = root["strokeScale"] as? Double { strokeScale = min(2.0, max(0.4, v)) }
        if let v = root["lineGap"] as? Double { lineGap = min(12, max(0, v)) }
        if let v = root["maxPrimaryLines"] as? Int { maxPrimaryLines = min(3, max(1, v)) }
        if let v = root["scale"] as? Double { scale = min(1.8, max(0.7, v)) }
        if let v = root["opacity"] as? Double { opacity = min(1, max(0.2, v)) }
        if let v = root["backdrop"] as? Double { backdrop = min(0.6, max(0, v)) }
        if let v = root["badge"] as? Bool { badge = v }
        if let v = root["offsetX"] as? Double { capDX = min(4000, max(-4000, v)) }   // 旧键迁移
        if let v = root["offsetY"] as? Double { capDY = min(4000, max(-4000, v)) }
        if let v = root["capDX"] as? Double { capDX = min(4000, max(-4000, v)) }
        if let v = root["capDY"] as? Double { capDY = min(4000, max(-4000, v)) }
        if let v = root["lyrDX"] as? Double { lyrDX = min(4000, max(-4000, v)) }
        if let v = root["lyrDY"] as? Double { lyrDY = min(4000, max(-4000, v)) }
        if let v = root["polDX"] as? Double { polDX = min(4000, max(-4000, v)) }
        if let v = root["polDY"] as? Double { polDY = min(4000, max(-4000, v)) }
        if let v = root["editMode"] as? Bool { editMode = v }
        if let v = root["systemFont"] as? Bool { systemFont = v }
        if let v = root["debugLog"] as? Bool { debugLog = v }
        if let v = root["hanFamily"] as? String { hanFamily = v }
        if let v = root["latinFamily"] as? String { latinFamily = v }
        if let v = root["testCard"] as? Bool { testCard = v }
        if let v = root["screenIndex"] as? Int { screenIndex = max(-1, v) }
        if let v = root["police"] as? Bool { police = v }
        if let v = root["policeMode"] as? Int { policeMode = min(1, max(0, v)) }
        if let v = root["deviceIndex"] as? Int { deviceIndex = v }
        if let v = root["acceptedNotice"] as? Int { acceptedNotice = v }
        if let v = root["policeStyle"] as? Int { policeStyle = min(5, max(0, v)) }
        if let v = root["policeScale"] as? Double { policeScale = min(1.6, max(0.6, v)) }
        if let v = root["lyric"] as? Bool { lyric = v }
        if let v = root["lyricScale"] as? Double { lyricScale = min(1.5, max(0.6, v)) }
        if let v = root["lyricSide"] as? Int { lyricSide = v == 1 ? 1 : 0 }
        if let v = root["enabled"] as? Bool { enabled = v }
    }

    /// 合并写回：控制台与浮层各自只改自己的键，互不覆盖
    /// 当前内存状态 → 字典（和 save() 写入的内容一致）
    func snapshotDict() -> [String: Any] {
        var doc: [String: Any] = [:]
        doc["preset"] = preset; doc["position"] = position; doc["autoFit"] = autoFit
        doc["strokeScale"] = strokeScale; doc["lineGap"] = lineGap; doc["maxPrimaryLines"] = maxPrimaryLines
        doc["scale"] = scale; doc["opacity"] = opacity; doc["backdrop"] = backdrop; doc["badge"] = badge
        doc["capDX"] = capDX; doc["capDY"] = capDY; doc["lyrDX"] = lyrDX; doc["lyrDY"] = lyrDY
        doc["polDX"] = polDX; doc["polDY"] = polDY
        doc["systemFont"] = systemFont; doc["testCard"] = testCard; doc["screenIndex"] = screenIndex
        doc["police"] = police; doc["policeScale"] = policeScale; doc["policeStyle"] = policeStyle
        doc["lyric"] = lyric; doc["lyricScale"] = lyricScale; doc["lyricSide"] = lyricSide
        doc["enabled"] = enabled; doc["acceptedNotice"] = acceptedNotice
        doc["deviceIndex"] = deviceIndex; doc["policeMode"] = policeMode
        doc["hanFamily"] = hanFamily; doc["latinFamily"] = latinFamily; doc["debugLog"] = debugLog
        return doc
    }

    func save() {
        var doc = document()
        doc["preset"] = preset; doc["position"] = position; doc["autoFit"] = autoFit
        doc["strokeScale"] = strokeScale; doc["lineGap"] = lineGap; doc["maxPrimaryLines"] = maxPrimaryLines
        doc["scale"] = scale; doc["opacity"] = opacity; doc["backdrop"] = backdrop; doc["badge"] = badge
        doc["capDX"] = capDX; doc["capDY"] = capDY; doc["lyrDX"] = lyrDX; doc["lyrDY"] = lyrDY
        doc["polDX"] = polDX; doc["polDY"] = polDY; doc["editMode"] = editMode
        doc["systemFont"] = systemFont; doc["testCard"] = testCard; doc["screenIndex"] = screenIndex
        doc["police"] = police; doc["policeScale"] = policeScale; doc["policeStyle"] = policeStyle
        doc["lyric"] = lyric; doc["lyricScale"] = lyricScale; doc["lyricSide"] = lyricSide
        doc["enabled"] = enabled; doc["acceptedNotice"] = acceptedNotice
        doc["deviceIndex"] = deviceIndex; doc["policeMode"] = policeMode
        doc["hanFamily"] = hanFamily; doc["latinFamily"] = latinFamily; doc["debugLog"] = debugLog
        if let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.file)
            stamp = (try? FileManager.default.attributesOfItem(atPath: Self.file.path))?[.modificationDate] as? Date
        }
    }
}

/// 设置改动后通知浮层重画
enum Redraw { static var fire: () -> Void = {} }
/// 调整模式开关（控制台面板只写文件，需要这里同步抓手窗口）
enum EditModeSync { static var fire: () -> Void = {} }
enum Resync { static var fire: () -> Void = {} }
enum SettingsUIRefresh { static var fire: () -> Void = {} }
enum SettingsPanel { static var isOpen = false }

enum Dbg {
    static func log(_ text: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SubCap/save-debug.log")
        let line = "\(Date().timeIntervalSince1970) \(text)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else { try? Data(line.utf8).write(to: url) }
    }
}

// MARK: - 上游配色/字号常量

enum Theme {
    static let ink = NSColor(srgbRed: 0xFA / 255, green: 0xFA / 255, blue: 0xFA / 255, alpha: 1)
    static let dim = NSColor(srgbRed: 0xE5 / 255, green: 0xE5 / 255, blue: 0xE5 / 255, alpha: 1)
    static let metaInk = NSColor(srgbRed: 0xC4 / 255, green: 0xC4 / 255, blue: 0xC8 / 255, alpha: 1)
    static let outline = NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x18 / 255, alpha: 1)
    static let radioTag = NSColor(srgbRed: 0xF3 / 255, green: 0x8D / 255, blue: 0xBD / 255, alpha: 1)
    static let npcTag = NSColor(srgbRed: 0xF7 / 255, green: 0xE6 / 255, blue: 0xA5 / 255, alpha: 1)
    static let policeInk = NSColor(srgbRed: 0x8F / 255, green: 0xC3 / 255, blue: 0xFF / 255, alpha: 1)

    static let captionPx: [CGFloat] = [24, 27, 32]
    static let lyricPx: [CGFloat] = [26, 30, 34]
    static let lyricLatinPx: [CGFloat] = [22, 25, 28]
    static let lyricLatin2Px: [CGFloat] = [17, 20, 23]
}

extension NSColor {
    convenience init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - 状态模型

struct Caption { var zh = ""; var src = ""; var label = ""; var kind = "" }

struct PoliceRow { var label = ""; var value = ""; var color = ""; var kind = ""
                  var dots: [Int] = []; var stages: [String] = []; var air = 0 }
struct PoliceCard {
    var state = ""
    var stateLabel = ""
    var traitsKnown = false
    var visual = ""
    var ageSeconds = -1
    var intelFilled = 0
    var intelTotal = 0
    var rows: [PoliceRow] = []
    var empty: Bool { rows.isEmpty && stateLabel.isEmpty }
}
struct Snapshot {
    var state = ""
    var level = -100.0
    var drops = 0
    var error = ""
    var captions: [Caption] = []
    var lyricNow = ""
    var lyricNowSrc = ""
    var lyricNext = ""
    var lyricNextSrc = ""
    var title = ""
    var artist = ""
    var audioId = ""
    var police: [String] = []
    var policeCard = PoliceCard()
}

func parse(_ data: Data) -> Snapshot? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    var s = Snapshot()
    s.state = root["state"] as? String ?? ""
    s.level = root["level_db"] as? Double ?? -100
    s.drops = root["drops"] as? Int ?? 0
    s.error = root["error"] as? String ?? ""
    for item in root["captions"] as? [[String: Any]] ?? [] {
        var c = Caption()
        c.zh = item["zh"] as? String ?? ""
        c.src = item["src"] as? String ?? ""
        c.label = item["label"] as? String ?? ""
        c.kind = item["kind"] as? String ?? item["channel"] as? String ?? ""
        if !c.zh.isEmpty || !c.src.isEmpty { s.captions.append(c) }
    }
    if let music = root["music"] as? [String: Any] {
        s.lyricNow = music["line"] as? String ?? ""
        s.lyricNowSrc = music["line_src"] as? String ?? ""
        s.lyricNext = music["next"] as? String ?? ""
        s.lyricNextSrc = music["next_src"] as? String ?? ""
        s.title = music["title"] as? String ?? ""
        s.artist = music["artist"] as? String ?? ""
        s.audioId = music["audio_id"] as? String ?? ""
    }
    if let police = root["police"] as? [String: Any] {
        s.police = (police["lines"] as? [String] ?? []).filter { !$0.isEmpty }
        if let card = police["card"] as? [String: Any], card["rows"] != nil {
            var parsed = PoliceCard()
            parsed.state = card["state"] as? String ?? ""
            parsed.stateLabel = card["stateLabel"] as? String ?? ""
            parsed.traitsKnown = card["traitsKnown"] as? Bool ?? false
            parsed.visual = card["visual"] as? String ?? ""
            parsed.ageSeconds = card["ageSeconds"] as? Int ?? -1
            if let intel = card["intel"] as? [String: Any] {
                parsed.intelFilled = intel["filled"] as? Int ?? 0
                parsed.intelTotal = intel["total"] as? Int ?? 0
            }
            for item in card["rows"] as? [[String: Any]] ?? [] {
                parsed.rows.append(PoliceRow(label: item["label"] as? String ?? "",
                                             value: item["value"] as? String ?? "",
                                             color: item["color"] as? String ?? "",
                                             kind: item["kind"] as? String ?? "",
                                             dots: item["dots"] as? [Int] ?? [],
                                             stages: item["stages"] as? [String] ?? [],
                                             air: item["air"] as? Int ?? 0))
            }
            s.policeCard = parsed
        }
    }
    return s
}

// MARK: - 浮层视图

enum Block: String, CaseIterable {
    case caption, lyric, police
    var title: String {
        switch self {
        case .caption: return "字幕"
        case .lyric: return "歌词"
        case .police: return "警频卡"
        }
    }
}

final class HUDView: NSView {
    var snap = Snapshot()
    var lastKey = ""
    private var lyricHistory: [(String, String)] = []
    private var lastLyricLine = ""
    private var lastLyricSrc = ""
    private var lastAudioId = ""
    private var lastSeen: [Block: Date] = [:]
    private let sampleHold: TimeInterval = 2.5     // 内容断了这么久才填示例，避免闪跳
    private var dragBlock: Block?
    private var dragAnchor: NSPoint = .zero
    private var dragStart: CGPoint = .zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// 窗口始终点击穿透；调整模式靠全局鼠标监听（见 AppDelegate），不会把桌面锁住
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 「完成」放在右上角，离字幕带/歌词栏都远，不会被误点
    var doneRect: NSRect {
        let w = 110 * k, h = 34 * k
        return NSRect(x: o.x + 1920 * 0.86 * k, y: o.y + 1080 * 0.03 * k, width: w, height: h)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    private var baseK: CGFloat { min(bounds.width / 1920, bounds.height / 1080) }
    private var k: CGFloat { baseK * CGFloat(OverlaySettings.shared.scale) }
    private var o: CGPoint {                      // 基础画布原点（不含缩放）
        CGPoint(x: (bounds.width - 1920 * baseK) / 2, y: (bounds.height - 1080 * baseK) / 2)
    }

    /// 以矩形自身中心为基准缩放，避免"整体缩放时字块跑位"
    private func scaledAboutCenter(_ rect: NSRect, by factor: CGFloat) -> NSRect {
        let dw = rect.width * (factor - 1) / 2
        let dh = rect.height * (factor - 1) / 2
        return rect.insetBy(dx: -dw, dy: -dh)
    }

    // MARK: 布局（绘制与拖动共用同一套矩形）

    private func offset(_ block: Block) -> CGPoint {
        let s = OverlaySettings.shared
        switch block {
        case .caption: return CGPoint(x: s.capDX, y: s.capDY)
        case .lyric: return CGPoint(x: s.lyrDX, y: s.lyrDY)
        case .police: return CGPoint(x: s.polDX, y: s.polDY)
        }
    }

    func setOffset(_ block: Block, _ value: CGPoint) {
        defer { Resync.fire() }
        let s = OverlaySettings.shared
        switch block {
        case .caption: s.capDX = value.x; s.capDY = value.y
        case .lyric: s.lyrDX = value.x; s.lyrDY = value.y
        case .police: s.polDX = value.x; s.polDY = value.y
        }
    }

    /// 推荐位置（偏移为 0 时）的矩形，单位是视图坐标
    func recommended(_ block: Block) -> NSRect {
        let s = OverlaySettings.shared
        let bk = baseK, origin = o
        let scale = CGFloat(s.scale)
        let preset = min(2, max(0, s.preset))
        var base: NSRect
        switch block {
        case .caption:
            let bandW = 1920 * 0.80 * bk
            let bandX = origin.x + 1920 * 0.10 * bk
            var top = origin.y + 1080 * 0.872 * bk
            var bottom = origin.y + 1080 * 0.95 * bk
            if s.position == 1 {
                top = origin.y + 1080 * 0.08 * bk
                bottom = origin.y + 1080 * 0.36 * bk
            } else if s.position == 2 {
                bottom = origin.y + 1080 * 0.748 * bk
                top = bottom - 1080 * 0.28 * bk
            }
            base = NSRect(x: bandX, y: top, width: bandW, height: max(24, bottom - top))
        case .lyric:
            let lk = bk * CGFloat(s.lyricScale)
            let x = s.lyricSide == 1 ? origin.x + 1920 * 0.015 * lk : origin.x + 1920 * 0.765 * lk
            base = NSRect(x: x, y: origin.y + 1080 * 0.34 * lk,
                          width: 1920 * 0.22 * lk, height: 1080 * 0.34 * lk)
        case .police:
            let pk = bk * CGFloat(s.policeScale)
            base = NSRect(x: origin.x + 1920 * 0.046 * pk, y: origin.y + 1080 * 0.078 * pk,
                          width: 1920 * 0.238 * pk, height: max(120, 1080 * 0.22 * pk))
        }
        _ = preset
        return scaledAboutCenter(base, by: scale)
    }

    /// 情报版外框：和绘制用同一个公式（头部 88 + 每行 31，画布单位）
    /// 情报卡即将绘制的行数（卡片与绿框共用，唯一来源）
    private var policeRowsForDisplay: Int {
        if !snap.policeCard.rows.isEmpty { return snap.policeCard.rows.count }
        if !snap.police.isEmpty { return snap.police.count }
        return wantsSample(.police) ? 6 : 1        // 测试样本固定 6 行
    }

    private func policePresetRect(_ base: NSRect) -> NSRect {
        let pk = k * CGFloat(OverlaySettings.shared.policeScale)
        let rows = CGFloat(policeRowsForDisplay)
        let h = (88 + rows * 31) * pk
        return NSRect(x: base.minX, y: base.minY, width: base.width, height: h)
    }

    func current(_ block: Block) -> NSRect {

        let base = recommended(block)
        let d = offset(block)
        return base.offsetBy(dx: CGFloat(d.x) * k, dy: CGFloat(d.y) * k)
    }

    // MARK: 文本工具

    private func attrs(_ size: CGFloat, color: NSColor, align: NSTextAlignment = .center,
                       medium: Bool = false, text: String) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byWordWrapping
        p.lineSpacing = 0
        return [.font: Typeface.font(text, size: size, medium: medium,
                                     system: OverlaySettings.shared.systemFont),
                .foregroundColor: color,
                .paragraphStyle: p]
    }

    private func height(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        string.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height
    }

    private func fitted(_ text: String, width: CGFloat, attributes: [NSAttributedString.Key: Any],
                        maxLines: Int) -> String {
        let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 12)
        let limit = (font.ascender - font.descender + font.leading) * 1.02 * CGFloat(maxLines)
        if height(NSAttributedString(string: text, attributes: attributes), width: width) <= limit + 1 { return text }
        var low = 0, high = text.count
        while low < high {
            let mid = (low + high + 1) / 2
            let probe = String(text.prefix(mid)) + "…"
            if height(NSAttributedString(string: probe, attributes: attributes), width: width) <= limit {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return String(text.prefix(low)) + "…"
    }

    private func drawStroked(_ string: NSAttributedString, in box: NSRect, size: CGFloat,
                             options: NSString.DrawingOptions) {
        // Qt 的 Text.Outline 是往字形外面扩一圈；AppKit 没有，这里用四向偏移"膨一圈"再压上填充
        var edge = string.attributes(at: 0, effectiveRange: nil)
        edge[.foregroundColor] = Theme.outline
        edge.removeValue(forKey: .strokeColor)
        let thickness = max(0.6, size * 0.045 * CGFloat(OverlaySettings.shared.strokeScale))
        let edgeString = NSAttributedString(string: string.string, attributes: edge)
        for (dx, dy) in [(-thickness, 0), (thickness, 0), (0, -thickness), (0, thickness),
                         (-thickness, -thickness), (thickness, thickness),
                         (-thickness, thickness), (thickness, -thickness)] {
            edgeString.draw(with: box.offsetBy(dx: dx, dy: dy), options: options)
        }
        string.draw(with: box, options: options)
    }

    @discardableResult
    private func draw(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                      attributes: [NSAttributedString.Key: Any], maxLines: Int = 0,
                      outline: Bool = true) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        var string = NSAttributedString(string: text, attributes: attributes)
        if maxLines > 0 {
            let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 12)
            let limit = (font.ascender - font.descender + font.leading) * 1.02 * CGFloat(maxLines)
            if height(string, width: width) > limit + 1 {
                string = NSAttributedString(string: fitted(text, width: width, attributes: attributes, maxLines: maxLines),
                                            attributes: attributes)
            }
        }
        let h = height(string, width: width)
        let box = NSRect(x: x, y: y, width: width, height: h + 2)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let size = (attributes[.font] as? NSFont)?.pointSize ?? 12
        if outline {
            drawStroked(string, in: box, size: size, options: options)
        } else {
            string.draw(with: box, options: options)
        }
        return h
    }

    private func drawRich(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                          attributes: [NSAttributedString.Key: Any], size: CGFloat) {
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let tag = ["电台:", "播客:", "路人:", "警频:", "电台：", "播客：", "路人：", "警频："]
                .first { line.hasPrefix($0) }
            let body: NSAttributedString
            if let tag {
                var tagAttrs = attributes
                tagAttrs[.foregroundColor] = tag.hasPrefix("路人") ? Theme.npcTag
                    : (tag.hasPrefix("警频") ? Theme.policeInk : Theme.radioTag)
                let combined = NSMutableAttributedString()
                combined.append(NSAttributedString(string: tag, attributes: tagAttrs))
                combined.append(NSAttributedString(string: String(line.dropFirst(tag.count)), attributes: attributes))
                body = combined
            } else {
                body = NSAttributedString(string: String(line), attributes: attributes)
            }
            drawStroked(body, in: NSRect(x: x, y: y + CGFloat(index) * size * 1.28, width: width, height: size * 2.4),
                        size: size, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private func drawBackdrop(_ rect: NSRect, alpha: Double, corner: CGFloat, ctx: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let colors = [NSColor.black.withAlphaComponent(0).cgColor,
                      NSColor.black.withAlphaComponent(alpha).cgColor,
                      NSColor.black.withAlphaComponent(alpha).cgColor,
                      NSColor.black.withAlphaComponent(0).cgColor] as CFArray
        let locations: [CGFloat] = [0, 0.22, 0.78, 1]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
            ctx.drawLinearGradient(gradient,
                                   start: CGPoint(x: rect.minX, y: rect.minY),
                                   end: CGPoint(x: rect.minX, y: rect.maxY),
                                   options: [])
        }
        ctx.restoreGState()
    }

    // MARK: 绘制

    /// 有内容就不填；空了超过 protection 才填示例（编辑模式和测试文本同一套规则）
    private func wantsSample(_ block: Block) -> Bool {
        let s = OverlaySettings.shared
        guard s.editMode || s.testCard else { return false }
        let last = lastSeen[block] ?? .distantPast
        return Date().timeIntervalSince(last) > sampleHold
    }

    override func draw(_ dirtyRect: NSRect) {
        let s = OverlaySettings.shared
        guard s.enabled, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setShouldSmoothFonts(true)
        ctx.clear(bounds)

        var data = snap
        if wantsSample(.caption), data.captions.isEmpty {
            data.captions = [Caption(zh: "测试字幕：这条长句用来验证自动缩字号和省略号，超出字幕带以后会自己缩小而不是被硬切掉。",
                                     src: "Test line: this long sentence checks the auto-fit path.",
                                     label: "电台:", kind: "radio")]
        }
        if wantsSample(.lyric), data.lyricNow.isEmpty, data.title.isEmpty {
            data.lyricNow = "And the city lights don't fade for us"
            data.lyricNowSrc = "and the city lights don't fade"
            data.title = "Neon Overdrive"
            data.artist = "The Vice Collective"
        }
        if wantsSample(.police), data.policeCard.empty, data.police.isEmpty {
            data.policeCard = PoliceCard(state: "heat", stateLabel: "通缉中", traitsKnown: true, visual: "lost",
                                         ageSeconds: 12, intelFilled: 5, intelTotal: 9, rows: [
                PoliceRow(label: "载具", value: "黑色 Infernus / 无牌", color: "#1C1C1E", kind: "vehicle"),
                PoliceRow(label: "嫌犯", value: "男性 · 30多岁 · 中等身材", kind: "suspect"),
                PoliceRow(label: "衣着", value: "白T恤 · 牛仔裤 · 白球鞋", kind: "clothing"),
                PoliceRow(label: "位置", value: "东北3号大街 · 新阿瓦隆公寓", kind: "location"),
                PoliceRow(label: "警力", value: "3 队 · 到场 2 · 空中 1", kind: "units",
                          dots: [2, 1], stages: ["on_scene", "on_scene", "en_route"], air: 1),
                PoliceRow(label: "事件", value: "警员倒地", kind: "event"),
            ])
        }

        drawCaptions(data, s, rect: current(.caption))
        drawLyrics(data, s, rect: current(.lyric))
        drawPolice(data, s, rect: current(.police))
        if s.editMode { drawEditGuides(ctx: ctx) }

        if DBG || s.badge {
            let info = "\(data.state)  \(Int(data.level))dB  drops=\(data.drops)  \(data.error)"
            _ = draw(info, x: o.x + 16 * k, y: o.y + 12 * k, width: 1200 * k,
                     attributes: attrs(14 * k, color: Theme.metaInk, align: .left, text: info), outline: false)
        }
    }

    private func drawCaptions(_ data: Snapshot, _ s: OverlaySettings, rect: NSRect) {
        let preset = min(2, max(0, s.preset))
        let desired = Theme.captionPx[preset] * k
        let width = rect.width
        let band = rect.height
        let primary = data.captions.map { $0.label + $0.zh }.filter { !$0.isEmpty }
        let secondary = data.captions.map { $0.src }.filter { !$0.isEmpty }.first ?? ""
        guard !primary.isEmpty else { return }
        let primaryText = primary.prefix(2).joined(separator: "\n")

        let probe = Typeface.font(primaryText, size: desired, system: s.systemFont)
        let ratio = (probe.ascender - probe.descender + probe.leading) / max(probe.pointSize, 1)
        let showSecondary = !secondary.isEmpty && band >= 9 + 12 * 1.8 * ratio
        let lines = band >= 6 + 3 + (2 + (showSecondary ? 0.8 : 0)) * 12 * ratio
            ? min(s.maxPrimaryLines, 2) : 1
        var px = desired
        if s.autoFit {
            px = fitSize(primaryText, secondary: showSecondary ? secondary : "", width: width,
                         band: band, desired: desired, maxLines: lines, gap: CGFloat(s.lineGap) * k)
        }

        var primaryAttrs = attrs(px, color: Theme.ink, text: primaryText)
        primaryAttrs[.font] = Typeface.font(primaryText, size: px, system: s.systemFont)
        var secondaryAttrs = attrs(px * 0.80, color: Theme.dim, text: secondary)
        secondaryAttrs[.font] = Typeface.font(secondary, size: px * 0.80, system: s.systemFont)

        let primaryTextFitted = s.autoFit ? fitted(primaryText, width: width, attributes: primaryAttrs, maxLines: lines)
                                          : primaryText
        let primaryHeight = height(NSAttributedString(string: primaryTextFitted, attributes: primaryAttrs), width: width)
        let secondaryHeight = showSecondary
            ? height(NSAttributedString(string: secondary, attributes: secondaryAttrs), width: width) : 0
        let spacing = CGFloat(s.lineGap) * k
        let block = primaryHeight + (showSecondary ? spacing + secondaryHeight : 0)
        var y = s.position == 1 ? rect.minY + 2 * k : rect.maxY - block - 2 * k

        if s.backdrop > 0.01 {
            let textWidth = min(width, NSAttributedString(string: primaryTextFitted, attributes: primaryAttrs)
                .boundingRect(with: NSSize(width: width, height: 4000),
                              options: [.usesLineFragmentOrigin, .usesFontLeading]).width)
            let padX = 16 * k, padY = 7 * k
            let plate = NSRect(x: rect.minX + (width - textWidth) / 2 - padX, y: y - padY,
                               width: textWidth + padX * 2, height: block + padY * 2)
            drawBackdrop(plate, alpha: s.backdrop, corner: 3 * k, ctx: NSGraphicsContext.current!.cgContext)
        }

        drawRich(primaryTextFitted, x: rect.minX, y: y, width: width, attributes: primaryAttrs, size: px)
        if showSecondary {
            y += primaryHeight + spacing
            _ = draw(secondary, x: rect.minX, y: y, width: width, attributes: secondaryAttrs, maxLines: 1)
        }
    }

    private func fitSize(_ text: String, secondary: String, width: CGFloat, band: CGFloat,
                         desired: CGFloat, maxLines: Int, gap: CGFloat) -> CGFloat {
        let system = OverlaySettings.shared.systemFont
        func block(_ size: CGFloat) -> CGFloat {
            var a = attrs(size, color: Theme.ink, text: text)
            a[.font] = Typeface.font(text, size: size, system: system)
            let fa = a[.font] as! NSFont
            let lineA = (fa.ascender - fa.descender + fa.leading) * 1.02
            var total = min(height(NSAttributedString(string: text, attributes: a), width: width),
                            lineA * CGFloat(maxLines))
            guard !secondary.isEmpty else { return total }
            var b = attrs(size * 0.80, color: Theme.dim, text: secondary)
            b[.font] = Typeface.font(secondary, size: size * 0.80, system: system)
            let fb = b[.font] as! NSFont
            total += gap + (fb.ascender - fb.descender + fb.leading) * 1.02
            return total
        }
        var lo: CGFloat = 12, hi = max(12, desired)
        if block(hi) <= band { return hi }
        while hi - lo > 0.5 {
            let mid = (lo + hi) / 2
            if block(mid) <= band { lo = mid } else { hi = mid }
        }
        return lo
    }

    private func drawLyrics(_ data: Snapshot, _ s: OverlaySettings, rect: NSRect) {
        guard s.lyric, !data.lyricNow.isEmpty || !data.title.isEmpty else { return }
        let lk = k * CGFloat(s.lyricScale)
        let preset = min(2, max(0, s.preset))
        let mainPx = Theme.lyricPx[preset] * lk
        let latinPx = Theme.lyricLatinPx[preset] * lk
        var y = rect.minY
        let limit = rect.maxY

        if !data.title.isEmpty {
            var titleAttrs = attrs(mainPx * 0.75, color: Theme.dim.withAlphaComponent(0.82), align: .left,
                                   medium: true, text: data.title)
            titleAttrs[.font] = Typeface.font(data.title, size: mainPx * 0.75, medium: true, system: s.systemFont)
            y += draw(data.title, x: rect.minX, y: y, width: rect.width, attributes: titleAttrs, maxLines: 2) + 2 * k
            if !data.artist.isEmpty {
                var artistAttrs = attrs(mainPx * 0.5625, color: Theme.metaInk.withAlphaComponent(0.65), align: .left,
                                        text: data.artist)
                artistAttrs[.font] = Typeface.font(data.artist, size: mainPx * 0.5625, system: s.systemFont)
                y += draw(data.artist, x: rect.minX, y: y, width: rect.width, attributes: artistAttrs, maxLines: 1) + 4 * k
            }
            y += 6 * k
        }
        // 过去的歌词先画（暗、逐条更淡），当前句在主位，下一句不再预告
        var y0 = y
        for (index, past) in lyricHistory.enumerated() {
            let pastPx = mainPx * 0.72
            let alpha = 0.38 + 0.12 * CGFloat(index)
            var pastAttrs = attrs(pastPx, color: Theme.dim.withAlphaComponent(alpha), align: .left, text: past.0)
            pastAttrs[.font] = Typeface.font(past.0, size: pastPx, system: s.systemFont)
            y0 += draw(past.0, x: rect.minX, y: y0, width: rect.width, attributes: pastAttrs, maxLines: 1)
            if !past.1.isEmpty, past.1 != past.0 {
                let pastSrcPx = pastPx * 0.80
                var pastSrcAttrs = attrs(pastSrcPx, color: Theme.dim.withAlphaComponent(alpha * 0.85),
                                         align: .left, text: past.1)
                pastSrcAttrs[.font] = Typeface.font(past.1, size: pastSrcPx, system: s.systemFont)
                y0 += pastPx * 0.10
                y0 += draw(past.1, x: rect.minX, y: y0, width: rect.width, attributes: pastSrcAttrs, maxLines: 1)
            }
            y0 += pastPx * 0.22
        }

        var nowText = data.lyricNow
        var gap = false
        if nowText.isEmpty, let last = lyricHistory.last {
            nowText = last.0                      // 句间空隙保留最后一句，不闪空
            gap = true
        }
        let nowPx = (Typeface.hasHan(nowText) ? mainPx : latinPx) * 0.85
        var nowAttrs = attrs(nowPx, color: gap ? Theme.dim : Theme.ink, align: .left, text: nowText)
        nowAttrs[.font] = Typeface.font(nowText, size: nowPx, system: s.systemFont)
        y0 += draw(nowText, x: rect.minX, y: y0, width: rect.width, attributes: nowAttrs, maxLines: 2)

        if !gap, !data.lyricNowSrc.isEmpty, data.lyricNowSrc != nowText, y0 < limit {
            let srcPx = nowPx * 0.80
            var srcAttrs = attrs(srcPx, color: Theme.dim, align: .left, text: data.lyricNowSrc)
            srcAttrs[.font] = Typeface.font(data.lyricNowSrc, size: srcPx, system: s.systemFont)
            y0 += srcPx * 0.16
            _ = draw(data.lyricNowSrc, x: rect.minX, y: y0, width: rect.width, attributes: srcAttrs, maxLines: 2)
        }
    }

    private func drawPolice(_ data: Snapshot, _ s: OverlaySettings, rect: NSRect) {
        // 总开关：情报版之前漏了这个判断，导致「显示警频卡」关掉也照画
        guard s.police else { return }
        // 没有通缉/搜索就不显示警频卡（不需要"已解除"这种蓝色状态）
        guard s.policeMode == 1 else { return }        // 简洁播报：只保留警频字幕
        let state = data.policeCard.state
        if state.isEmpty && data.policeCard.rows.isEmpty { return }   // 有事实就显示
        drawPoliceIntel(data, s, rect: rect)
    }

    // MARK: 警频 · 情报版（A+）

    private func icon(_ kind: String, in r: NSRect, color: NSColor) {
        let path = NSBezierPath()
        path.lineWidth = max(1, 1.5 * r.width / 24)
        color.setStroke()
        color.setFill()
        switch kind {
        case "vehicle":
            path.appendRoundedRect(NSRect(x: r.minX, y: r.minY + r.height * 0.35,
                                          width: r.width, height: r.height * 0.42), xRadius: 2, yRadius: 2)
            path.appendRoundedRect(NSRect(x: r.minX + r.width * 0.22, y: r.minY + r.height * 0.12,
                                          width: r.width * 0.56, height: r.height * 0.35), xRadius: 2, yRadius: 2)
            path.stroke()
            for cx in [0.18, 0.72] {
                NSBezierPath(ovalIn: NSRect(x: r.minX + r.width * CGFloat(cx), y: r.minY + r.height * 0.62,
                                            width: r.width * 0.2, height: r.width * 0.2)).stroke()
            }
        case "suspect":
            NSBezierPath(ovalIn: NSRect(x: r.midX - r.width * 0.2, y: r.minY,
                                        width: r.width * 0.4, height: r.height * 0.4)).stroke()
            let body = NSBezierPath()
            body.appendArc(withCenter: CGPoint(x: r.midX, y: r.minY + r.height * 0.95),
                           radius: r.width * 0.42, startAngle: 200, endAngle: 340)
            body.lineWidth = path.lineWidth
            body.stroke()
        case "clothing":
            let shirt = NSBezierPath()
            shirt.move(to: CGPoint(x: r.minX + r.width * 0.3, y: r.minY))
            shirt.line(to: CGPoint(x: r.minX + r.width * 0.7, y: r.minY))
            shirt.line(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.22))
            shirt.line(to: CGPoint(x: r.maxX - r.width * 0.12, y: r.minY + r.height * 0.45))
            shirt.line(to: CGPoint(x: r.minX + r.width * 0.72, y: r.minY + r.height * 0.3))
            shirt.line(to: CGPoint(x: r.minX + r.width * 0.72, y: r.maxY))
            shirt.line(to: CGPoint(x: r.minX + r.width * 0.28, y: r.maxY))
            shirt.line(to: CGPoint(x: r.minX + r.width * 0.28, y: r.minY + r.height * 0.3))
            shirt.line(to: CGPoint(x: r.minX + r.width * 0.12, y: r.minY + r.height * 0.45))
            shirt.line(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.22))
            shirt.close()
            shirt.lineWidth = max(1, 1.2 * r.width / 24)
            shirt.stroke()
        case "location":
            NSBezierPath(ovalIn: NSRect(x: r.minX + r.width * 0.18, y: r.minY,
                                        width: r.width * 0.64, height: r.width * 0.64)).stroke()
            let tail = NSBezierPath()
            tail.move(to: CGPoint(x: r.minX + r.width * 0.24, y: r.minY + r.height * 0.5))
            tail.line(to: CGPoint(x: r.minX + r.width * 0.76, y: r.minY + r.height * 0.5))
            tail.line(to: CGPoint(x: r.midX, y: r.maxY))
            tail.close()
            tail.fill()
        case "units":
            path.appendRoundedRect(NSRect(x: r.minX, y: r.minY + r.height * 0.35,
                                          width: r.width * 0.86, height: r.height * 0.5), xRadius: 2, yRadius: 2)
            path.move(to: CGPoint(x: r.minX + r.width * 0.16, y: r.minY + r.height * 0.35))
            path.line(to: CGPoint(x: r.minX + r.width * 0.6, y: r.minY))
            path.stroke()
        default:
            let tri = NSBezierPath()
            tri.move(to: CGPoint(x: r.midX, y: r.minY))
            tri.line(to: CGPoint(x: r.maxX, y: r.maxY))
            tri.line(to: CGPoint(x: r.minX, y: r.maxY))
            tri.close()
            tri.lineWidth = max(1, 1.4 * r.width / 24)
            tri.stroke()
            NSRect(x: r.midX - 0.8, y: r.minY + r.height * 0.45, width: 1.6, height: r.height * 0.3).fill()
        }
    }

    private func drawPoliceIntel(_ data: Snapshot, _ s: OverlaySettings, rect: NSRect) {
        let card = data.policeCard
        if card.empty && data.police.isEmpty { return }
        let pk = k * CGFloat(s.policeScale)
        let stateText = card.stateLabel.isEmpty ? "警频" : card.stateLabel
        let wanted = !(stateText == "已解除")
        let accent = wanted ? NSColor(srgbRed: 0xE8 / 255, green: 0x58 / 255, blue: 0x60 / 255, alpha: 1)
                            : NSColor(srgbRed: 0x8F / 255, green: 0xC3 / 255, blue: 0xFF / 255, alpha: 1)

        var rows = card.rows
        if rows.isEmpty { rows = data.police.map { PoliceRow(label: "", value: $0, kind: "") } }

        // 事实超过 60 秒没有更新：降亮度而不是删卡（与上游一致）
        let stale = card.ageSeconds > 60
        if stale { NSGraphicsContext.current?.cgContext.setAlpha(0.55) }
        defer { if stale { NSGraphicsContext.current?.cgContext.setAlpha(1.0) } }

        let width = rect.width
        let padX = 18 * pk
        let headerH = 78 * pk
        let rowH = 31 * pk
        let height = headerH + CGFloat(rows.count) * rowH + 10 * pk
        let box = NSRect(x: rect.minX, y: rect.minY, width: width, height: height)

        // 底
        let panel = NSBezierPath(roundedRect: box, xRadius: 12 * pk, yRadius: 12 * pk)
        NSColor(srgbRed: 0.031, green: 0.035, blue: 0.051, alpha: 0.76).setFill()
        panel.fill()
        NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
        panel.lineWidth = 1
        panel.stroke()

        // 徽章
        let badge = NSRect(x: box.minX + padX, y: box.minY + 18 * pk, width: 22 * pk, height: 28 * pk)
        let shield = NSBezierPath()
        shield.move(to: CGPoint(x: badge.midX, y: badge.minY))
        shield.line(to: CGPoint(x: badge.maxX, y: badge.minY + badge.height * 0.22))
        shield.line(to: CGPoint(x: badge.minX + badge.width * 0.86, y: badge.minY + badge.height * 0.72))
        shield.line(to: CGPoint(x: badge.midX, y: badge.maxY))
        shield.line(to: CGPoint(x: badge.minX + badge.width * 0.14, y: badge.minY + badge.height * 0.72))
        shield.line(to: CGPoint(x: badge.minX, y: badge.minY + badge.height * 0.22))
        shield.close()
        accent.setFill()
        shield.fill()
        let hole = NSBezierPath()
        let inner = badge.insetBy(dx: badge.width * 0.26, dy: badge.height * 0.24)
        hole.move(to: CGPoint(x: inner.midX, y: inner.minY))
        hole.line(to: CGPoint(x: inner.maxX, y: inner.minY + inner.height * 0.22))
        hole.line(to: CGPoint(x: inner.minX + inner.width * 0.84, y: inner.minY + inner.height * 0.7))
        hole.line(to: CGPoint(x: inner.midX, y: inner.maxY))
        hole.line(to: CGPoint(x: inner.minX + inner.width * 0.16, y: inner.minY + inner.height * 0.7))
        hole.line(to: CGPoint(x: inner.minX, y: inner.minY + inner.height * 0.22))
        hole.close()
        NSColor(srgbRed: 0.031, green: 0.035, blue: 0.051, alpha: 0.95).setFill()
        hole.fill()

        // 状态 + 英文 + 目视 + 时间
        var stateAttrs = attrs(21 * pk, color: Theme.ink, align: .left, medium: true, text: stateText)
        stateAttrs[.font] = Typeface.font(stateText, size: 21 * pk, medium: true, system: s.systemFont)
        _ = draw(stateText, x: badge.maxX + 12 * pk, y: box.minY + 14 * pk,
                 width: width * 0.55, attributes: stateAttrs, outline: false)
        var kicker = attrs(9.5 * pk, color: accent.withAlphaComponent(0.85), align: .left, text: "POLICE · BOLO")
        kicker[.font] = Typeface.font("POLICE", size: 9.5 * pk, medium: true, system: s.systemFont)
        kicker[.kern] = 1.4 * pk
        _ = draw("POLICE · BOLO", x: badge.maxX + 13 * pk, y: box.minY + 43 * pk,
                 width: width * 0.5, attributes: kicker, outline: false)

        // 上游 visual.state 实际取值：lost / regained / visual / reported / suspected
        let visualText: String
        switch card.visual {
        case "lost": visualText = "目视丢失"
        case "regained": visualText = "目视恢复"
        case "visual": visualText = "目视接触"
        case "reported": visualText = "监控目击"
        case "suspected": visualText = "目击者线索"
        default: visualText = ""
        }
        if !visualText.isEmpty {
            var vAttrs = attrs(13 * pk, color: Theme.metaInk.withAlphaComponent(0.85), align: .left, text: visualText)
            vAttrs[.font] = Typeface.font(visualText, size: 13 * pk, system: s.systemFont)
            _ = draw(visualText, x: box.minX + width * 0.42, y: box.minY + 20 * pk,
                     width: width * 0.2, attributes: vAttrs, outline: false)
        }
        if card.ageSeconds >= 0 {
            let stamp = card.ageSeconds < 60 ? "\(card.ageSeconds) 秒前" : "\(card.ageSeconds / 60) 分钟前"
            var tAttrs = attrs(11.5 * pk, color: Theme.metaInk.withAlphaComponent(0.6), align: .left, text: stamp)
            tAttrs[.font] = Typeface.font(stamp, size: 11.5 * pk, system: s.systemFont)
            _ = draw(stamp, x: box.minX + width * 0.42, y: box.minY + 40 * pk,
                     width: width * 0.22, attributes: tAttrs, outline: false)
        }

        // 情报完整度
        let slots = max(1, card.intelTotal)
        let segW = 8 * pk, segGap = 4 * pk
        let segTotalW = CGFloat(slots) * segW + CGFloat(slots - 1) * segGap
        let segX = box.maxX - padX - segTotalW
        for index in 0..<slots {
            let r = NSRect(x: segX + CGFloat(index) * (segW + segGap), y: box.minY + 26 * pk,
                           width: segW, height: 5 * pk)
            let path = NSBezierPath(roundedRect: r, xRadius: 1.5 * pk, yRadius: 1.5 * pk)
            (index < card.intelFilled ? accent : NSColor(calibratedWhite: 1, alpha: 0.16)).setFill()
            path.fill()
        }
        let intelText = "情报 \(card.intelFilled)/\(slots)"
        var iAttrs = attrs(10.5 * pk, color: Theme.metaInk.withAlphaComponent(0.65), align: .right, text: intelText)
        iAttrs[.font] = Typeface.font(intelText, size: 10.5 * pk, system: s.systemFont)
        _ = draw(intelText, x: segX - 40 * pk, y: box.minY + 36 * pk, width: segTotalW + 40 * pk,
                 attributes: iAttrs, outline: false)

        // 分隔线
        NSColor(calibratedWhite: 1, alpha: 0.10).setFill()
        NSRect(x: box.minX + padX, y: box.minY + headerH - 6 * pk, width: width - padX * 2, height: 1).fill()

        var y = box.minY + headerH + 6 * pk
        let iconBox: CGFloat = 20 * pk
        let gap: CGFloat = 9 * pk
        let labelBox: CGFloat = 44 * pk

        for row in rows {
            let rowMid = y + rowH / 2
            // 图标：按行中线居中
            icon(row.kind, in: NSRect(x: box.minX + padX, y: rowMid - 8 * pk,
                                      width: iconBox, height: 16 * pk),
                 color: NSColor(calibratedWhite: 0.78, alpha: 0.9))

            // 标签：与值同基线
            var lAttrs = attrs(11 * pk, color: Theme.metaInk.withAlphaComponent(0.65), align: .left, text: row.label)
            lAttrs[.font] = Typeface.font(row.label, size: 11 * pk, system: s.systemFont)
            let labelH = NSAttributedString(string: row.label, attributes: lAttrs)
                .boundingRect(with: NSSize(width: labelBox, height: 100),
                              options: [.usesLineFragmentOrigin]).height
            _ = draw(row.label, x: box.minX + padX + iconBox + gap, y: rowMid - labelH / 2,
                     width: labelBox, attributes: lAttrs, outline: false)

            var valueX = box.minX + padX + iconBox + gap + labelBox + gap
            if !row.color.isEmpty, let chip = NSColor(hex: row.color), chip.brightnessComponent > 0.16 {
                let d = 6.5 * pk
                let chipR = NSRect(x: valueX, y: rowMid - d / 2, width: d, height: d)
                chip.setFill()
                NSBezierPath(ovalIn: chipR).fill()
                NSColor(calibratedWhite: 1, alpha: 0.35).setStroke()
                let ring = NSBezierPath(ovalIn: chipR)
                ring.lineWidth = 0.8
                ring.stroke()
                valueX += d + 6 * pk
            }

            // 右侧可视化：地面单位的分段条 + 到场比例（空中已在文字里）
            var rightReserve: CGFloat = 0
            if row.kind == "units", !row.stages.isEmpty {
                let ground = row.stages.filter { !$0.contains("air") }
                let total = max(1, ground.count)
                let onScene = ground.filter { $0.contains("on_scene") }.count
                let enRoute = ground.filter {
                    $0.contains("en_route") || $0.contains("pursuit") || $0.contains("search")
                }.count
                let barW = 52 * pk, barH = 6 * pk
                let barX = box.maxX - padX - 32 * pk - barW
                NSColor(calibratedWhite: 1, alpha: 0.16).setFill()
                NSBezierPath(roundedRect: NSRect(x: barX, y: rowMid - barH / 2, width: barW, height: barH),
                             xRadius: barH / 2, yRadius: barH / 2).fill()
                var cursor = barX
                func segment(_ count: Int, _ color: NSColor) {
                    guard count > 0 else { return }
                    let w = barW * CGFloat(count) / CGFloat(total)
                    color.setFill()
                    NSBezierPath(roundedRect: NSRect(x: cursor, y: rowMid - barH / 2,
                                                     width: max(w - 1, 1), height: barH),
                                 xRadius: barH / 2, yRadius: barH / 2).fill()
                    cursor += w
                }
                segment(onScene, accent)
                segment(enRoute, NSColor(srgbRed: 0xE8 / 255, green: 0xA5 / 255, blue: 0x4A / 255, alpha: 1))
                let ratio = "\(onScene)/\(total)"
                var rAttrs = attrs(11 * pk, color: Theme.metaInk.withAlphaComponent(0.8), align: .left, text: ratio)
                rAttrs[.font] = Typeface.font(ratio, size: 11 * pk, system: s.systemFont)
                let rH = NSAttributedString(string: ratio, attributes: rAttrs)
                    .boundingRect(with: NSSize(width: 40, height: 100), options: [.usesLineFragmentOrigin]).height
                _ = draw(ratio, x: barX + barW + 6 * pk, y: rowMid - rH / 2, width: 30 * pk,
                         attributes: rAttrs, outline: false)
                rightReserve = 32 * pk + barW + 8 * pk
            }

            var vAttrs = attrs(14.5 * pk, color: Theme.ink, align: .left, text: row.value)
            vAttrs[.font] = Typeface.font(row.value, size: 14.5 * pk, system: s.systemFont)
            let maxW = box.maxX - padX - rightReserve - valueX
            let text = fitted(row.value, width: maxW, attributes: vAttrs, maxLines: 1)
            let vH = NSAttributedString(string: text, attributes: vAttrs)
                .boundingRect(with: NSSize(width: maxW, height: 100), options: [.usesLineFragmentOrigin]).height
            _ = draw(text, x: valueX, y: rowMid - vH / 2, width: maxW, attributes: vAttrs,
                     maxLines: 1, outline: false)
            y += rowH
        }
    }

    // MARK: 警频 · 通知条

    // MARK: 警频 · 转播条

    // MARK: 警频 · 方格

    // MARK: 警频 · 清单

    // MARK: 调整模式

    /// 抓手：贴在每一块左边缘的小竖条，不压文字
    private func grip(_ rect: NSRect) -> NSRect {
        let h = max(22, 26 * k), w = max(7, 8 * k)
        return NSRect(x: rect.minX - (w + 10 * k), y: rect.midY - h / 2, width: w, height: h)
    }

    private func drawEditGuides(ctx: CGContext) {
        for block in Block.allCases {
            let preferred = recommended(block)
            let now = current(block)
            let active = dragBlock == block
            let d = offset(block)
            let moved = d.x != 0 || d.y != 0

            if active, block != .police {      // 警频卡只留把手，不描绿框
                ctx.saveGState()
                ctx.setLineDash(phase: 0, lengths: [5, 4])
                ctx.setStrokeColor(NSColor.systemGreen.withAlphaComponent(0.45).cgColor)
                ctx.setLineWidth(1)
                ctx.stroke(now)
                ctx.restoreGState()
            }

            let here = grip(now)
            let home = grip(preferred)

            // 推荐位置的抓手：只有动过或正在拖时才画，避免平时满屏记号
            if moved || active {
                ctx.saveGState()
                ctx.setLineDash(phase: 0, lengths: [2, 2])
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(1)
                ctx.stroke(home)
                ctx.restoreGState()
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
                ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: home.midX, y: home.midY))
                ctx.addLine(to: CGPoint(x: here.midX, y: here.midY))
                ctx.strokePath()
                ctx.restoreGState()
            }

            let color = active ? NSColor.systemGreen : (moved ? NSColor.systemBlue : NSColor.white.withAlphaComponent(0.45))
            ctx.saveGState()
            ctx.setFillColor(color.withAlphaComponent(0.92).cgColor)
            let path = CGPath(roundedRect: here, cornerWidth: here.width / 2, cornerHeight: here.width / 2, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        }

    }

    func beginEdit(at p: NSPoint) {
        guard OverlaySettings.shared.editMode else { return }
        if doneRect.contains(p) {
            OverlaySettings.shared.editMode = false
            OverlaySettings.shared.save()
            Redraw.fire()
            return
        }
        var hit: Block?
        for block in Block.allCases where current(block).insetBy(dx: -12, dy: -12).contains(p) {
            hit = block
        }

        dragBlock = hit
        dragAnchor = p
        if let block = hit { dragStart = offset(block) }
        needsDisplay = true
    }

    func continueEdit(at p: NSPoint) {
        guard OverlaySettings.shared.editMode, let block = dragBlock else { return }
        var dx = dragStart.x + Double((p.x - dragAnchor.x) / k)
        var dy = dragStart.y + Double((p.y - dragAnchor.y) / k)
        let snap: Double = 14
        dx = abs(dx) < snap ? 0 : (dx / 2).rounded() * 2
        dy = abs(dy) < snap ? 0 : (dy / 2).rounded() * 2
        setOffset(block, CGPoint(x: dx, y: dy))
        needsDisplay = true
    }

    func endEdit() {
        guard dragBlock != nil else { return }
        dragBlock = nil
        needsDisplay = true
        // 不落盘：拖动只是预览，等用户点「保存」（否则关窗口时判定为"已保存"，不会提示）
        SettingsUIRefresh.fire()
    }

    func apply(_ next: Snapshot) {
        let now = Date()
        if !next.captions.isEmpty { lastSeen[.caption] = now }
        if !next.lyricNow.isEmpty || !next.title.isEmpty { lastSeen[.lyric] = now }
        if !next.police.isEmpty { lastSeen[.police] = now }
        // 换句时把上一句压进历史（最多留两条），形成"滚出去"的效果
        if !next.audioId.isEmpty, next.audioId != lastAudioId {
            lastAudioId = next.audioId
            lyricHistory.removeAll()
            lastLyricLine = ""
            lastLyricSrc = ""
        }
        if !next.lyricNow.isEmpty, next.lyricNow != lastLyricLine {
            if !lastLyricLine.isEmpty {
                lyricHistory.append((lastLyricLine, lastLyricSrc))
                if lyricHistory.count > 2 { lyricHistory.removeFirst() }
            }
            lastLyricLine = next.lyricNow
        }
        if !next.lyricNowSrc.isEmpty { lastLyricSrc = next.lyricNowSrc }
        let key = "\(next.state)|\(next.captions.map { $0.zh + $0.src + $0.label }.joined(separator: "|"))|\(next.lyricNow)|\(next.lyricNext)|\(next.title)|\(next.police.joined(separator: "|"))|\(next.error)|\(next.drops)"
        snap = next
        if DBG { needsDisplay = true; return }
        if key != lastKey { lastKey = key; needsDisplay = true }
    }
}

// MARK: - 轮询

func merge(_ parts: [Snapshot]) -> Snapshot {
    var out = Snapshot()
    var seen = Set<String>()
    for part in parts {
        if part.state == "LOCKED" { out.state = "LOCKED" }
        if out.state.isEmpty { out.state = part.state }
        out.level = max(out.level, part.level)
        out.drops += part.drops
        if out.error.isEmpty { out.error = part.error }
        for c in part.captions where seen.insert("\(c.label)|\(c.zh)|\(c.src)").inserted { out.captions.append(c) }
        if out.lyricNow.isEmpty { out.lyricNow = part.lyricNow }
        if out.lyricNowSrc.isEmpty { out.lyricNowSrc = part.lyricNowSrc }
        if out.lyricNext.isEmpty { out.lyricNext = part.lyricNext }
        if out.lyricNextSrc.isEmpty { out.lyricNextSrc = part.lyricNextSrc }
        if out.title.isEmpty { out.title = part.title }
        if out.audioId.isEmpty { out.audioId = part.audioId }
        if out.artist.isEmpty { out.artist = part.artist }
        if out.police.isEmpty { out.police = part.police }
        if out.policeCard.empty, !part.policeCard.empty { out.policeCard = part.policeCard }
    }
    if out.state.isEmpty { out.state = "SEARCHING" }
    return out
}

final class Poller: NSObject {
    var views: [HUDView] = []
    var timer: Timer?
    var inFlight = false

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private var lastSettingsStamp: Date?
    private var lastEditMode = false

    func tick() {
        // 文件一变就重画：控制台面板只写文件，不会调 Redraw.fire()
        let stamp = (try? FileManager.default.attributesOfItem(atPath: OverlaySettings.file.path))?[.modificationDate] as? Date
        if SettingsPanel.isOpen {
            // 设置面板开着时以内存为准，别用磁盘把用户的预览冲掉
            lastSettingsStamp = stamp
        } else if stamp != lastSettingsStamp {
            lastSettingsStamp = stamp
            OverlaySettings.shared.load(force: true)
            if OverlaySettings.shared.editMode != lastEditMode {
                lastEditMode = OverlaySettings.shared.editMode
                EditModeSync.fire()
            }
            views.forEach { $0.layer?.opacity = Float(OverlaySettings.shared.opacity); $0.needsDisplay = true }
        }
        if inFlight || !OverlaySettings.shared.enabled { return }
        inFlight = true
        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [Int: Snapshot] = [:]
        for (index, url) in STATES.enumerated() {
            group.enter()
            var request = URLRequest(url: url)
            request.timeoutInterval = 0.6
            request.cachePolicy = .reloadIgnoringLocalCacheData
            URLSession.shared.dataTask(with: request) { data, _, _ in
                defer { group.leave() }
                guard let data, let snapshot = parse(data) else { return }
                lock.lock(); collected[index] = snapshot; lock.unlock()
            }.resume()
        }
        if OverlaySettings.shared.editMode || OverlaySettings.shared.testCard {
            views.forEach { $0.needsDisplay = true }     // 保护期到点后示例要自己冒出来
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.inFlight = false
            let snapshot = merge(STATES.indices.compactMap { collected[$0] })
            self.views.forEach { $0.apply(snapshot) }
        }
    }
}

// MARK: - 设置面板（SwiftUI）

final class SettingsStore: ObservableObject {
    @Published var preset = 1 { didSet { apply("preset") } }
    @Published var position = 0 { didSet { apply("position") } }
    @Published var scale = 1.0 { didSet { apply("scale") } }
    @Published var autoFit = true { didSet { apply("autoFit") } }
    @Published var maxPrimaryLines = 2 { didSet { apply("maxPrimaryLines") } }
    @Published var strokeScale = 1.0 { didSet { apply("strokeScale") } }
    @Published var lineGap = 3.0 { didSet { apply("lineGap") } }
    @Published var backdrop = 0.0 { didSet { apply("backdrop") } }
    @Published var opacity = 1.0 { didSet { apply("opacity") } }
    @Published var capDX = 0.0 { didSet { apply("capDX") } }
    @Published var capDY = 0.0 { didSet { apply("capDY") } }
    @Published var lyrDX = 0.0 { didSet { apply("lyrDX") } }
    @Published var lyrDY = 0.0 { didSet { apply("lyrDY") } }
    @Published var polDX = 0.0 { didSet { apply("polDX") } }
    @Published var polDY = 0.0 { didSet { apply("polDY") } }
    @Published var lyric = true { didSet { apply("lyric") } }
    @Published var lyricScale = 1.0 { didSet { apply("lyricScale") } }
    @Published var lyricSide = 0 { didSet { apply("lyricSide") } }
    @Published var police = true { didSet { apply("police") } }
    @Published var policeScale = 1.0 { didSet { apply("policeScale") } }
    @Published var policeStyle = 5 { didSet { apply("policeStyle") } }
    @Published var policeMode = 1 { didSet { apply("policeMode") } }
    @Published var badge = false { didSet { apply("badge") } }
    @Published var systemFont = false { didSet { apply("systemFont") } }
    @Published var debugLog = false { didSet { apply("debugLog") } }
    @Published var hanFamily = "" { didSet { apply("hanFamily") } }
    @Published var latinFamily = "" { didSet { apply("latinFamily") } }
    @Published var testCard = false { didSet { apply("testCard") } }
    @Published var screenIndex = -1 { didSet { apply("screenIndex") } }
    @Published var enabled = true { didSet { apply("enabled") } }
    @Published var dirty = false
    private var ready = false

    init() {
        let s = OverlaySettings.shared
        preset = s.preset; position = s.position; scale = s.scale; autoFit = s.autoFit
        maxPrimaryLines = s.maxPrimaryLines; strokeScale = s.strokeScale; lineGap = s.lineGap
        backdrop = s.backdrop; opacity = s.opacity
        capDX = s.capDX; capDY = s.capDY; lyrDX = s.lyrDX; lyrDY = s.lyrDY; polDX = s.polDX; polDY = s.polDY
        lyric = s.lyric; lyricScale = s.lyricScale; lyricSide = s.lyricSide
        police = s.police; policeScale = s.policeScale; policeStyle = s.policeStyle
        policeMode = s.policeMode; badge = s.badge
        systemFont = s.systemFont; testCard = s.testCard; enabled = s.enabled
        hanFamily = s.hanFamily; latinFamily = s.latinFamily; debugLog = s.debugLog
        screenIndex = s.screenIndex
        ready = true
    }

    /// 设置从磁盘载入后重新同步，避免用默认值覆盖（之前警频样式会被打回战术）
    func syncFromSettings() {
        let s = OverlaySettings.shared
        ready = false
        preset = s.preset; position = s.position; scale = s.scale; autoFit = s.autoFit
        maxPrimaryLines = s.maxPrimaryLines; strokeScale = s.strokeScale; lineGap = s.lineGap
        backdrop = s.backdrop; opacity = s.opacity
        capDX = s.capDX; capDY = s.capDY; lyrDX = s.lyrDX; lyrDY = s.lyrDY; polDX = s.polDX; polDY = s.polDY
        lyric = s.lyric; lyricScale = s.lyricScale; lyricSide = s.lyricSide
        police = s.police; policeScale = s.policeScale; policeStyle = s.policeStyle
        policeMode = s.policeMode; badge = s.badge
        systemFont = s.systemFont; testCard = s.testCard; enabled = s.enabled
        hanFamily = s.hanFamily; latinFamily = s.latinFamily; debugLog = s.debugLog
        screenIndex = s.screenIndex
        Typeface.hanOverride = s.hanFamily          // 撤销/重载后字体也要跟着回滚
        Typeface.latinOverride = s.latinFamily
        ready = true
    }

    private func apply(_ field: String) {
        guard ready else { return }
        let s = OverlaySettings.shared
        switch field {
        case "preset": s.preset = preset
        case "position": s.position = position
        case "scale": s.scale = scale
        case "autoFit": s.autoFit = autoFit
        case "maxPrimaryLines": s.maxPrimaryLines = maxPrimaryLines
        case "strokeScale": s.strokeScale = strokeScale
        case "lineGap": s.lineGap = lineGap
        case "backdrop": s.backdrop = backdrop
        case "opacity": s.opacity = opacity
        case "capDX": s.capDX = capDX
        case "capDY": s.capDY = capDY
        case "lyrDX": s.lyrDX = lyrDX
        case "lyrDY": s.lyrDY = lyrDY
        case "polDX": s.polDX = polDX
        case "polDY": s.polDY = polDY
        case "lyric": s.lyric = lyric
        case "lyricScale": s.lyricScale = lyricScale
        case "lyricSide": s.lyricSide = lyricSide
        case "police": s.police = police
        case "policeScale": s.policeScale = policeScale
        case "policeStyle": s.policeStyle = policeStyle
        case "policeMode": s.policeMode = policeMode
        case "badge": s.badge = badge
        case "systemFont": s.systemFont = systemFont
        case "debugLog":
            s.debugLog = debugLog
            if HostRunner.shared.running {          // 宿主侧要重启才换日志落点
                HostRunner.shared.stop()
                HostRunner.shared.start { _ in }
            }
        case "hanFamily": s.hanFamily = hanFamily; Typeface.hanOverride = hanFamily
        case "latinFamily": s.latinFamily = latinFamily; Typeface.latinOverride = latinFamily
        case "testCard": s.testCard = testCard
        case "screenIndex": s.screenIndex = screenIndex
        case "enabled": s.enabled = enabled
        default: break
        }
        dirty = true                       // 只做预览，点「保存」才落盘
        Redraw.fire()
    }

    /// 与磁盘内容逐键比较，避免 dirty 标记漏置导致「关窗口不提示」
    func debugLog(_ text: String) { appendDebugLog(text) }

    func hasUnsaved() -> Bool {
        let current = OverlaySettings.shared.snapshotDict()
        guard let data = try? Data(contentsOf: OverlaySettings.file),
              let disk = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return !current.isEmpty }

        func number(_ v: Any?) -> Double? {
            // 注意：Swift 会把 NSNumber(1) 也桥接成 Bool，所以不排除 Bool，统一按数值比
            (v as? NSNumber)?.doubleValue
        }

        var diff: String?
        for (key, value) in current where key != "editMode" {
            guard let stored = disk[key] else { continue }
            if let a = number(stored), let b = number(value) {
                if abs(a - b) > 0.0001 { diff = "\(key): \(a) → \(b)"; break }
            } else if let a = stored as? Bool, let b = value as? Bool {
                if a != b { diff = "\(key): \(a) → \(b)"; break }
            } else if "\(stored)" != "\(value)" {
                diff = "\(key): \(stored) → \(value)"; break
            }
        }
        debugLog("hasUnsaved diff=\(diff ?? "none")")
        return diff != nil
    }

    func saveNow() {
        OverlaySettings.shared.save()
        dirty = false
    }

    func revert() {
        OverlaySettings.shared.load(force: true)
        syncFromSettings()
        dirty = false
        Redraw.fire()
    }

    /// reset() 之后一次性写回全部
    func applyAll() {
        let fields = ["preset","position","scale","autoFit","maxPrimaryLines","strokeScale","lineGap",
                      "backdrop","opacity","capDX","capDY","lyrDX","lyrDY","polDX","polDY",
                      "lyric","lyricScale","lyricSide","police","policeScale","policeStyle",
                      "badge","systemFont","testCard","screenIndex","enabled",
                      "hanFamily","latinFamily"]
        let s = OverlaySettings.shared
        ready = false
        s.preset = preset; s.position = position; s.scale = scale; s.autoFit = autoFit
        s.maxPrimaryLines = maxPrimaryLines; s.strokeScale = strokeScale; s.lineGap = lineGap
        s.backdrop = backdrop; s.opacity = opacity
        s.capDX = capDX; s.capDY = capDY; s.lyrDX = lyrDX; s.lyrDY = lyrDY; s.polDX = polDX; s.polDY = polDY
        s.lyric = lyric; s.lyricScale = lyricScale; s.lyricSide = lyricSide
        s.police = police; s.policeScale = policeScale; s.policeStyle = policeStyle; s.badge = badge
        s.systemFont = systemFont; s.testCard = testCard; s.enabled = enabled
        s.screenIndex = screenIndex
        s.hanFamily = hanFamily; s.latinFamily = latinFamily
        Typeface.hanOverride = hanFamily; Typeface.latinOverride = latinFamily
        dirty = true
        ready = true
        _ = fields
        Redraw.fire()
    }

    func reset() {
        preset = 1; position = 0; scale = 1; autoFit = true; maxPrimaryLines = 2
        strokeScale = 1; lineGap = 3; backdrop = 0; opacity = 1
        capDX = 0; capDY = 0; lyrDX = 0; lyrDY = 0; polDX = 0; polDY = 0
        lyric = true; lyricScale = 1; lyricSide = 0
        police = true; policeScale = 1; policeStyle = 5; badge = false; systemFont = false; testCard = false; screenIndex = -1
        hanFamily = ""; latinFamily = ""; Typeface.hanOverride = ""; Typeface.latinOverride = ""
        debugLog = false
        enabled = true
        applyAll()
    }
}

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @State private var selectedTab = 0

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
            captionTab.tabItem { Label("字幕", systemImage: "textformat") }.tag(0)
            lyricPoliceTab.tabItem { Label("歌词/警频", systemImage: "music.note.list") }.tag(1)
            dataTab.tabItem { Label("数据", systemImage: "externaldrive") }.tag(2)
            layoutTab.tabItem { Label("布局", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }.tag(3)
            }

            Divider()
            HStack(spacing: 10) {
                Text(store.hasUnsaved() ? "有未保存的改动" : "已保存")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("撤销改动") { store.revert() }
                    .controlSize(.regular)
                    .disabled(!store.hasUnsaved())
                Button {
                    store.saveNow()
                } label: {
                    Text("保存").frame(width: 64)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!store.hasUnsaved())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
        .frame(width: 560, height: 640)
        .onReceive(NotificationCenter.default.publisher(for: .openDataTab)) { _ in
            selectedTab = 2
        }

    }

    // 合并后的歌词 · 警频
    private var lyricPoliceTab: some View {
        Form {
            Section {
                Toggle("显示歌词", isOn: $store.lyric)
                Picker("位置", selection: $store.lyricSide) {
                    Text("右侧").tag(0); Text("左侧").tag(1)
                }
                .pickerStyle(.segmented)
                slider("缩放", $store.lyricScale, 0.6...1.5, "%.2f×", reset: 1.0)
            } header: {
                Text("歌词")
            }

            Section {
                Toggle("显示警频卡", isOn: $store.police)
                Picker("显示模式", selection: $store.policeMode) {
                    Text("详细信息").tag(1); Text("只显示播报").tag(0)
                }
                .pickerStyle(.segmented)
                slider("缩放", $store.policeScale, 0.6...1.6, "%.2f×", reset: 1.0)
            } header: {
                Text("警频")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: 字幕

    private var screenPicker: some View {
        Picker("显示屏幕", selection: $store.screenIndex) {
            Text("所有屏幕").tag(-1)
            ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { index, screen in
                Text("\(index + 1). \(screen.localizedName)").tag(index)
            }
        }
    }

    private var captionTab: some View {
        Form {
            Section("大小") {
                Picker("字号档", selection: $store.preset) {
                    Text("小 24").tag(0); Text("中 27").tag(1); Text("大 32").tag(2)
                }
                .pickerStyle(.segmented)
                slider("整体缩放", $store.scale, 0.7...1.6, "%.2f×", reset: 1.0)
            }
            Section("位置") {
                Picker("显示位置", selection: $store.position) {
                    Text("原生下方").tag(0); Text("顶部").tag(1); Text("原生上方").tag(2)
                }
                .pickerStyle(.segmented)
            }
            Section {
                slider("描边粗细", $store.strokeScale, 0.4...2.0, "%.2f×", reset: 1.0)
                slider("中英行距", $store.lineGap, 0...12, "%.0f px", reset: 3)
                Picker("主行最多", selection: $store.maxPrimaryLines) {
                    Text("1 行").tag(1); Text("2 行").tag(2)
                }
                Toggle("按带宽自动缩字号 + 省略号", isOn: $store.autoFit)
            } header: {
                Text("排版")
            } footer: {
                Text("关掉自动缩字号后，三档字号按 24 / 27 / 32 原值显示。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("可读性") {
                slider("底衬暗带", $store.backdrop, 0...0.6, "%.0f%%", scale: 100, reset: 0)
                Toggle("左上角状态角标", isOn: $store.badge)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: 歌词

    private var lyricTab: some View {
        Form {
            Section {
                Toggle("显示歌词", isOn: $store.lyric)
                Picker("位置", selection: $store.lyricSide) {
                    Text("右侧").tag(0); Text("左侧").tag(1)
                }
                .pickerStyle(.segmented)
                slider("缩放", $store.lyricScale, 0.6...1.5, "%.2f×", reset: 1.0)
            } footer: {
                Text("当前句中文 + 英文，上一句滚到上方并逐条变淡；换歌自动清空。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: 数据

    @State private var dataRootPath = OverlaySettings.dataRoot.path
    @State private var libraryStatus = ""
    @State private var downloading = false
    @State private var checking = false
    @State private var devices: [HostRunner.DeviceEntry] = []
    @State private var deviceStatus = ""
    @State private var justChecked = false
    @State private var accessDenied = DiskAccess.lastKnownDenied
    @State private var accessChecking = false
    @State private var accessChecked = DiskAccess.lastProbeFinished
    @State private var fontFamilies: [String] = NSFontManager.shared.availableFontFamilies.sorted()
    @State private var micGranted = MicAccess.granted
    @State private var micChecking = false

    private var dataTab: some View {
        Form {
            Section {
                HStack {
                    Text("采集设备")
                    Spacer()
                    Picker("", selection: Binding(
                        get: { OverlaySettings.shared.deviceIndex },
                        set: { newValue in
                            OverlaySettings.shared.deviceIndex = newValue
                            OverlaySettings.shared.save()
                            HostRunner.shared.stop()
                            HostRunner.shared.start { _ in }
                        })) {
                        Text("系统默认输入").tag(-1)
                        ForEach(devices) { d in
                            Text("[\(d.id)] \(d.label)").tag(d.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240, alignment: .trailing)
                }
                LabeledContent("麦克风权限") {
                    Text(micGranted ? "已授权" : MicAccess.label)
                        .font(.system(size: 11))
                        .foregroundStyle(micGranted ? Color.secondary : Color.orange)
                }
                HStack(spacing: 8) {
                    Button("刷新设备列表") { refreshDevices() }
                        .controlSize(.small)
                    Button(micChecking ? "等待授权…" : "获取权限") { requestMicAccess() }
                        .controlSize(.small)
                        .disabled(micChecking)
                    Spacer()
                }
            } header: {
                Text("音频输入")
            }

            Section {
                LabeledContent("识别库位置") {
                    Text(dataRootPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 240, alignment: .trailing)
                }
                LabeledContent("状态") {
                    HStack(spacing: 6) {
                        if checking {
                            ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 12)
                        } else if justChecked {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.green)
                                .transition(.opacity)
                        }
                        Text(checking ? "正在检查…" : (justChecked ? "已刷新 · " + libraryStatus : libraryStatus))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .contentTransition(.opacity)
                    }
                    .animation(.easeInOut(duration: 0.2), value: checking)
                    .animation(.easeInOut(duration: 0.2), value: justChecked)
                }
                LabeledContent("识别库权限") {
                    Text(accessChecking ? "正在等系统授权…"
                         : (!accessChecked ? "未检查 · 点下面「获取权限」"
                            : (accessDenied ? "未授权 · 读不了识别库" : "可以读取")))
                        .font(.system(size: 11))
                        .foregroundStyle(accessDenied ? Color.orange : Color.secondary)
                }
                HStack(spacing: 8) {
                    Button("选择…") { self.chooseDataRoot() }
                    Button("打开目录") { NSWorkspace.shared.open(URL(fileURLWithPath: self.dataRootPath)) }
                    Button(checking ? "检查中…" : "重新检查") { self.runCheck() }
                        .disabled(checking)
                    Button(accessChecking ? "等待授权…" : "获取权限") { attemptPermission() }
                        .disabled(accessChecking)
                    Spacer()
                }
                .controlSize(.small)
            } header: {
                Text("位置")
            }

            Section {
                Toggle("记录调试日志", isOn: $store.debugLog)
            } header: {
                Text("调试")
            }

            Section {
                LabeledContent("导入字体") {
                    Button("导入字体…") { importFonts() }
                        .controlSize(.small)
                }
                LabeledContent("中文字体") {
                    Picker("", selection: $store.hanFamily) {
                        Text("自动（思源黑体）").tag("")
                        ForEach(fontFamilies, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 240, alignment: .trailing)
                }
                LabeledContent("英文字体") {
                    Picker("", selection: $store.latinFamily) {
                        Text("自动（Roboto Condensed）").tag("")
                        ForEach(fontFamilies, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 240, alignment: .trailing)
                }
            } header: {
                Text("字体")
            }

            Section {
                ForEach([("light", "电台 + 歌曲", "约 120 MB"),
                         ("street", "加街头路人", "约 220 MB"),
                         ("full", "全量含警频", "约 2.4 GB")], id: \.0) { row in
                    LabeledContent(row.1) {
                        HStack(spacing: 10) {
                            Text(row.2).font(.system(size: 11)).foregroundStyle(.secondary)
                            Button(self.downloading ? "下载中…" : "下载") { self.startDownload(row.0) }
                                .controlSize(.small)
                                .disabled(self.downloading)
                        }
                    }
                }
                if downloading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在下载，进度见数据目录里的 download.log").font(.system(size: 11))
                    }
                }
            } header: {
                Text("下载识别库")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("下载到识别库位置：\(dataRootPath)/GameSub")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Text("警频包下载约 2.4 GB；解包并重建索引后会占约 6 GB，需要至少 12 GB 空闲空间。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        }
        .formStyle(.grouped)
        .onAppear {
            self.refreshLibrary(); self.refreshDevices()
            accessDenied = DiskAccess.lastKnownDenied
            accessChecked = DiskAccess.lastProbeFinished
            fontFamilies = NSFontManager.shared.availableFontFamilies.sorted()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            micGranted = MicAccess.granted
            guard !accessChecking else { return }
            accessDenied = DiskAccess.lastKnownDenied
            accessChecked = DiskAccess.lastProbeFinished
        }
    }

    /// 点一下就把系统授权窗口叫出来：open() 会挂住等用户点「允许」，
    /// 所以必须离开主线程，并给一个超时兜底（系统不弹窗时也能给出结论）。
    private func attemptPermission() {
        guard !accessChecking else { return }
        accessChecking = true
        let manifest = URL(fileURLWithPath: dataRootPath).appendingPathComponent("GameSub/resources.json")
        DispatchQueue.global(qos: .userInitiated).async {
            let state = DiskAccess.probeWithTimeout(manifest, seconds: 40)
            DispatchQueue.main.async {
                accessChecking = false
                accessChecked = true
                switch state {
                case .ok:
                    accessDenied = false
                    DiskAccess.lastKnownDenied = false
                    HostRunner.shared.stop()
                    HostRunner.shared.start { _ in }
                case .denied:
                    accessDenied = true
                    DiskAccess.lastKnownDenied = true
                    DiskAccess.openPrivacySettings()
                case .missing:
                    accessDenied = false
                }
            }
        }
    }

    private func importFonts() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedFileTypes = ["otf", "ttf", "ttc"]
        panel.prompt = "导入"
        panel.message = "选择字体文件（.otf / .ttf），会复制到识别库目录的 fonts/ 下"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let dest = URL(fileURLWithPath: dataRootPath).appendingPathComponent("fonts")
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        } catch {
            let alert = NSAlert()
            alert.messageText = "fonts 目录建不了"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        var copied = 0
        var failed: [String] = []
        for url in panel.urls {
            let target = dest.appendingPathComponent(url.lastPathComponent)
            do {
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.copyItem(at: url, to: target)
                copied += 1
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        Typeface.registerAll()
        fontFamilies = NSFontManager.shared.availableFontFamilies.sorted()
        Redraw.fire()
        if !failed.isEmpty {
            let alert = NSAlert()
            alert.messageText = "有 \(failed.count) 个文件没导入成功"
            alert.informativeText = failed.joined(separator: "、")
            alert.runModal()
        }
    }

    private func chooseDataRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "用这个目录"
        panel.message = "选择识别库要放的位置（可在外置盘上）"
        if panel.runModal() == .OK, let url = panel.url {
            OverlaySettings.setDataRoot(url)
            dataRootPath = url.path
            accessDenied = DiskAccess.lastKnownDenied
            HostRunner.shared.stop()
            HostRunner.shared.start { _ in }
            refreshLibrary()
        }
    }

    private func startDownload(_ profile: String) {
        downloading = true
        HostRunner.shared.download(profile) { error in
            DispatchQueue.main.async {
                if !error.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "下载没有启动"
                    alert.informativeText = error
                    alert.runModal()
                }
                let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
                    self.refreshLibrary()
                    if FileManager.default.fileExists(atPath: URL(fileURLWithPath: self.dataRootPath)
                        .appendingPathComponent("GameSub/resources.json").path) {
                        t.invalidate()
                        self.downloading = false
                        HostRunner.shared.stop()
                        HostRunner.shared.start { _ in }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }

    /// 麦克风权限：已经丢了就点回来；采集卡走的就是这条授权
    private func requestMicAccess() {
        guard !micChecking else { return }
        micChecking = true
        MicAccess.request { ok in
            micChecking = false
            micGranted = ok
            if ok {
                HostRunner.shared.stop()
                HostRunner.shared.start { _ in }
            } else {
                MicAccess.openSettings()
            }
        }
    }

    private func refreshDevices() {
        deviceStatus = "读取中…"
        HostRunner.shared.listDevices { list in
            devices = list
            deviceStatus = list.isEmpty ? "没有找到输入设备" : "\(list.count) 个输入设备"
        }
    }

    private func runCheck() {
        guard !checking else { return }
        checking = true
        justChecked = false
        DispatchQueue.main.async {
            self.refreshLibrary()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.checking = false
                self.justChecked = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                    self.justChecked = false
                }
            }
        }
    }

    /// 扫描识别库必须在后台做：外置盘会触发系统授权，主线程同步访问会把弹窗卡死
    private func refreshLibrary() {
        let root = dataRootPath
        DispatchQueue.global(qos: .userInitiated).async {
            let gameSub = URL(fileURLWithPath: root).appendingPathComponent("GameSub")
            let manifest = gameSub.appendingPathComponent("resources.json")
            let exists = FileManager.default.fileExists(atPath: manifest.path)
            let size = exists ? Self.folderSize(gameSub) : 0
            DispatchQueue.main.async {
                self.libraryStatus = exists
                    ? "已就绪 · " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
                    : "还没有识别库"
            }
        }
    }

    private static func folderSize(_ url: URL) -> Int {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let f as URL in e {
            total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }


    // MARK: 布局

    private var layoutTab: some View {
        Form {
            Section("输出") {
                screenPicker
            }
            Section("当前偏移") {
                offsetRow("字幕", $store.capDX, $store.capDY)
                offsetRow("歌词", $store.lyrDX, $store.lyrDY)
                offsetRow("警频卡", $store.polDX, $store.polDY)
            }
            Section {
                HStack {
                    Button("恢复默认") { store.reset() }
                    Spacer()
                    Button("全部复位") {
                        store.capDX = 0; store.capDY = 0
                        store.lyrDX = 0; store.lyrDY = 0
                        store.polDX = 0; store.polDY = 0
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func offsetRow(_ title: String, _ dx: Binding<Double>, _ dy: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(String(format: "%+.0f, %+.0f", dx.wrappedValue, dy.wrappedValue))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(dx.wrappedValue == 0 && dy.wrappedValue == 0 ? .secondary : .primary)
            Button("复位") { dx.wrappedValue = 0; dy.wrappedValue = 0 }
                .controlSize(.small)
                .disabled(dx.wrappedValue == 0 && dy.wrappedValue == 0)
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ format: String, scale: Double = 1, reset: Double) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 12)                       // 把滑条整体推到右边
            Slider(value: value, in: range).frame(width: 168)
            Text(String(format: format, value.wrappedValue * scale))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
            Button {
                value.wrappedValue = reset
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(abs(value.wrappedValue - reset) < 0.0001)
            .help("恢复默认")
        }
    }
}

enum StatusIcon {
    static func make() -> NSImage? {
        let candidates: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("MenuBarIcon.png") ?? URL(fileURLWithPath: ""),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("hud/menubar.png"),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("menubar.png"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let image = NSImage(contentsOf: url) {
                image.size = NSSize(width: 18, height: 18)
                image.isTemplate = true          // 菜单栏深浅色自动适配
                return image
            }
        }
        return nil
    }
}

final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private var window: NSWindow?
    private let store: SettingsStore

    init(store: SettingsStore) {
        self.store = store
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func hide() {
        SettingsPanel.isOpen = false
        window?.orderOut(nil)
    }

    /// SwiftUI 每次布局都会调用 layout()，在这里顺手压掉滚动条，不用定时器
    final class SettingsHostingView<Content: View>: NSHostingView<Content> {
        override func layout() {
            super.layout()
            SettingsHostingView.strip(self)
        }

        static func strip(_ view: NSView) {
            if let scroll = view as? NSScrollView {
                if scroll.hasVerticalScroller { scroll.hasVerticalScroller = false }
                if scroll.hasHorizontalScroller { scroll.hasHorizontalScroller = false }
                if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
                if let v = scroll.verticalScroller, !v.isHidden { v.isHidden = true; v.alphaValue = 0 }
                if let h = scroll.horizontalScroller, !h.isHidden { h.isHidden = true }
            }
            view.subviews.forEach(strip)
        }
    }

    private func stripScrollers(_ view: NSView) {
        if let scroll = view as? NSScrollView {
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            scroll.hasVerticalScroller = false       // 不要那条粗条
            scroll.hasHorizontalScroller = false
            scroll.verticalScroller?.isHidden = true
            scroll.horizontalScroller?.isHidden = true
            scroll.verticalScroller?.alphaValue = 0
        }
        view.subviews.forEach(stripScrollers)
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            hideScrollBars(in: window)
            beginLiveEdit()
            return
        }
        let hosting = SettingsHostingView(rootView: SettingsView(store: store))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 690),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "浮层设置"
        w.contentView = hosting
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
        hideScrollBars(in: w)
        beginLiveEdit()
    }

    /// 打开设置面板即进入调整模式（抓手出现，改动实时生效）；关掉面板即退出并保存
    private func beginLiveEdit() {
        SettingsPanel.isOpen = true
        guard !OverlaySettings.shared.editMode else { return }
        OverlaySettings.shared.editMode = true
        OverlaySettings.shared.save()
        Redraw.fire()
    }

    private func endLiveEdit() {
        guard OverlaySettings.shared.editMode else { return }
        OverlaySettings.shared.editMode = false
        OverlaySettings.shared.save()
        Redraw.fire()
    }

    func windowWillClose(_ notification: Notification) {
        SettingsPanel.isOpen = false
        endLiveEdit()
    }

    private enum SaveChoice { case cancel, discard, save }

    @discardableResult
    private func askUnsaved(_ title: String, _ message: String) -> SaveChoice {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "保存")          // .alertFirstButtonReturn
        alert.addButton(withTitle: "不保存")        // second
        alert.addButton(withTitle: "取消")          // third
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    /// 关闭窗口：未保存则询问
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        store.debugLog("windowShouldClose dirty=\(store.hasUnsaved())")
        guard store.hasUnsaved() else { endLiveEdit(); return true }
        switch askUnsaved("有未保存的设置", "关闭前要保存这次的改动吗？") {
        case .cancel: return false
        case .discard:
            store.revert()
            endLiveEdit()
            return true
        case .save:
            store.saveNow()
            endLiveEdit()
            return true
        }
    }

    private func hideScrollBars(in window: NSWindow) {
        stripScrollers(window.contentView ?? NSView())
    }
}

// MARK: - 拖动抓手（小组透明窗口，点在自己的地盘上，不会落到桌面）

final class EditHandleView: NSView {
    var onDown: ((NSPoint) -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onUp: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func screen(_ event: NSEvent) -> NSPoint {
        guard let frame = window?.frame else { return .zero }
        let p = event.locationInWindow
        return NSPoint(x: frame.minX + p.x, y: frame.minY + p.y)
    }
    override func mouseDown(with event: NSEvent) { onDown?(screen(event)) }
    override func mouseDragged(with event: NSEvent) { onDrag?(screen(event)) }
    override func mouseUp(with event: NSEvent) { onUp?() }
}

extension Notification.Name {
    static let enterEditMode = Notification.Name("SubCap.enterEditMode")
    static let openDataTab = Notification.Name("SubCap.openDataTab")
}

// MARK: - 识别库可读性（库在非启动卷上时，没授权会静默 EPERM）

enum DiskAccess {
    enum State: Equatable { case ok, denied, missing }

    /// 必须真的 open(2) 一次：fileExists 对 TCC 拦截和父目录无执行权限都返回 false，
    /// 那样会把「没权限」误判成「没装库」。
    static func probe(_ url: URL) -> State {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            _ = try handle.read(upToCount: 16)
            try? handle.close()
            return .ok
        } catch let error as NSError {
            if error.domain == NSPOSIXErrorDomain, error.code == 2 || error.code == 20 { return .missing }
            if error.domain == NSCocoaErrorDomain, error.code == 4 || error.code == 260 { return .missing }
            // 13=EACCES，1=EPERM；FileHandle 会把二者包成 Cocoa 257（读）或 513（写）—都要按「没权限」处理，
            // 否则界面会把权限问题说成「还没装识别库」，把用户引去下 2.4 GB。
            if error.domain == NSPOSIXErrorDomain, error.code == 1 || error.code == 13 { return .denied }
            if error.domain == NSCocoaErrorDomain, error.code == 257 || error.code == 513 { return .denied }
            return .denied
        }
    }

    static var libraryURL: URL {
        OverlaySettings.dataRoot.appendingPathComponent("GameSub/resources.json")
    }

    static var libraryDenied: Bool { probe(libraryURL) == .denied }

    /// 界面只读这个缓存：open() 在等系统弹窗时会挂住，不能放进 SwiftUI 的 body / 菜单构造
    static var lastKnownDenied = false
    static var lastProbeFinished = false

    /// 宿主崩溃时把原因写进了 host.log，读尾巴判断是不是权限问题
    static func hostLogTail(_ bytes: Int = 4000) -> String {
        let url = OverlaySettings.support.appendingPathComponent("host.log")
        guard let data = try? Data(contentsOf: url) else { return "" }
        return String(decoding: data.suffix(bytes), as: UTF8.self)
    }

    static var hostLogShowsPermissionError: Bool {
        let tail = hostLogTail()
        return tail.contains("Operation not permitted") || tail.contains("PermissionError")
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

final class ProbeBox: @unchecked Sendable { var value: DiskAccess.State = .missing }

extension DiskAccess {
    /// 带超时的探针：系统把授权弹窗压住了（或压根不弹）时 open() 会永久挂起，
    /// 这里 25 秒没结果就按「没权限」处理，保证界面一定会给出提示。
    static private let probeLock = NSLock()
    static private var probeBusy = false

    static func probeWithTimeout(_ url: URL, seconds: Double = 25) -> State {
        probeLock.lock()
        if probeBusy {                       // 已经有一个探针挂在系统窗口上：不再叠一个线程
            probeLock.unlock()
            return .denied
        }
        probeBusy = true
        probeLock.unlock()
        defer {
            probeLock.lock(); probeBusy = false; probeLock.unlock()
        }
        let gate = DispatchSemaphore(value: 0)
        let box = ProbeBox()
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = probe(url)
            gate.signal()
        }
        let state: State = gate.wait(timeout: .now() + seconds) == .timedOut ? .denied : box.value
        lastProbeFinished = true
        lastKnownDenied = (state == .denied)
        return state
    }
}

/// 麦克风（采集卡走的就是这条权限）——被系统回收时宿主会一直 -100 dB
enum MicAccess {
    static var granted: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    static var label: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "已授权"
        case .denied: return "被拒绝"
        case .restricted: return "受系统限制"
        case .notDetermined: return "未决定 · 点「获取权限」"
        @unknown default: return "未知"
        }
    }

    /// 已经授权时直接返回 true；未决定才会弹系统窗口
    static func request(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            DispatchQueue.main.async { done(ok) }
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// 调试日志：超过 512 KB 轮转成 .1，别让它无限长
func appendDebugLog(_ text: String) {
    guard OverlaySettings.shared.debugLog else { return }   // 用户侧默认不写日志
    let dir = OverlaySettings.support
    let url = dir.appendingPathComponent("save-debug.log")
    let rotated = dir.appendingPathComponent("save-debug.log.1")
    let line = "\(Date().timeIntervalSince1970) \(text)\n"
    let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    if size > 512 * 1024 {
        try? FileManager.default.removeItem(at: rotated)
        try? FileManager.default.moveItem(at: url, to: rotated)
    }
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
    } else {
        try? Data(line.utf8).write(to: url)
    }
}

/// 全局调试日志：宿主启动链路（AppDelegate 与 HostRunner 都要写）
func subcapLog(_ text: String) { appendDebugLog(text) }

// MARK: - 内嵌宿主进程（打包成 app 时用）

final class HostRunner {
    static let shared = HostRunner()
    private var process: Process?
    private var startingSince: Date?
    var onStateChange: (() -> Void)?
    /// 识别库因系统授权读不了时回调（否则表现是「没字幕也没人告诉你」）
    var onAccessBlocked: ((String) -> Void)?
    /// 探针发现库里没有 resources.json —— 该引导下载，而不是报权限错
    var onLibraryMissing: (() -> Void)?
    private var retriedPortConflict = false

    var running: Bool { process?.isRunning ?? false }
    /// 刚 spawn、还没确认就绪的窗口期（避免重试和手动点击互相踩）
    var busy: Bool {
        guard let t = startingSince else { return false }
        return Date().timeIntervalSince(t) < 8
    }
    var active: Bool { running || busy }

    private var executable: URL? {
        guard let res = Bundle.main.resourceURL else { return nil }
        let path = res.appendingPathComponent("host/SubCapHost")
        return FileManager.default.fileExists(atPath: path.path) ? path : nil
    }

    var available: Bool { executable != nil }

    func start(completion: ((String?) -> Void)? = nil) {
        guard let exe = executable else {
            subcapLog("host.start: 没有内嵌宿主"); completion?("这个包里没有内嵌识别宿主"); return }
        if running { subcapLog("host.start: 已在运行"); completion?(nil); return }
        let root = OverlaySettings.dataRoot
        let resources = root.appendingPathComponent("GameSub/resources.json")
        // 探针必须离开主线程：系统没授权时 open() 会一直挂着等弹窗，主线程得留着画菜单
        startingSince = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let access = DiskAccess.probeWithTimeout(resources)
            DispatchQueue.main.async {
                subcapLog("host.start: probe=\(access) root=\(root.path)")
                DiskAccess.lastKnownDenied = (access == .denied)
                if access == .denied {
                    self.startingSince = nil
                    self.onStateChange?()
                    self.onAccessBlocked?("读取 \(resources.path) 被系统拒绝（Operation not permitted）。")
                    completion?(nil)
                    return
                }
                if access == .missing {
                    self.startingSince = nil
                    self.onStateChange?()
                    self.onLibraryMissing?()
                    completion?(nil)
                    return
                }
                self.spawn(exe: exe, root: root, resources: resources, completion: completion)
            }
        }
    }

    private func spawn(exe: URL, root: URL, resources: URL, completion: ((String?) -> Void)?) {
        // 日志写在本地配置目录，不碰外置盘
        let logURL = OverlaySettings.support.appendingPathComponent("host.log")

        let p = Process()
        p.executableURL = exe
        p.arguments = ["--port", "8766", "--resources", resources.path]
        if OverlaySettings.shared.deviceIndex >= 0 {
            p.arguments! += ["--device", String(OverlaySettings.shared.deviceIndex)]
        }
        var env = ProcessInfo.processInfo.environment
        env["GTA6_SUB_BUNDLED"] = "1"
        env["GTA6_SUB_DATA"] = root.path
        env["GTA6_SUB_PARENT_WATCH"] = "1"
        let logging = OverlaySettings.shared.debugLog
        env["SUBCAP_LOG"] = logging ? "1" : "0"
        p.environment = env
        if logging {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: logURL) {
                p.standardOutput = handle
                p.standardError = handle
            }
        } else {
            p.standardOutput = FileHandle.nullDevice     // 用户侧不落盘
            p.standardError = FileHandle.nullDevice
        }
        do { try p.run() } catch {
            startingSince = nil
            subcapLog("host.spawn 失败：\(error.localizedDescription)")
            completion?("启动失败：\(error.localizedDescription)")
            return
        }
        subcapLog("host.spawn ok pid=\(p.processIdentifier)")
        retriedPortConflict = false
        process = p
        startingSince = Date()
        onStateChange?()
        // 8 秒后如果进程已退出，清掉启动中标记，允许下次重试
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self else { return }
            if self.process?.isRunning != true {
                let blocked = DiskAccess.hostLogShowsPermissionError
                let portBusy = DiskAccess.hostLogTail().contains("Address already in use")
                self.startingSince = nil; self.process = nil
                self.onStateChange?()
                if blocked {
                    self.onAccessBlocked?("宿主进程启动即退：host.log 里是 Operation not permitted。")
                } else if portBusy {
                    // 上一个宿主还没退干净：等一下自动重来一次，别让用户面对「没字幕也没提示」
                    subcapLog("host.port 8766 被占用，准备重试")
                    if !self.retriedPortConflict {
                        self.retriedPortConflict = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                            self?.start { _ in }
                        }
                    }
                }
            }
        }
        completion?(nil)
    }

    struct DeviceEntry: Identifiable, Hashable {
        var id: Int
        var label: String
    }

    /// 让用户直接选设备，不做任何猜测
    func listDevices(_ completion: @escaping ([DeviceEntry]) -> Void) {
        guard let exe = executable else { completion([]); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = exe
            p.arguments = ["--list-devices"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            do { try p.run() } catch { completion([]); return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            var entries: [DeviceEntry] = []
            for line in text.split(separator: "\n") {
                let cols = line.split(separator: "\t").map(String.init)
                guard cols.count >= 5, let index = Int(cols[0]) else { continue }
                entries.append(DeviceEntry(id: index, label: "\(cols[4])（\(cols[2])）"))
            }
            DispatchQueue.main.async { completion(entries) }
        }
    }

    func download(_ profile: String, completion: @escaping (String) -> Void) {
        guard let exe = executable else { completion("这个包里没有内嵌识别宿主"); return }
        let root = OverlaySettings.dataRoot
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--download", profile]
        var env = ProcessInfo.processInfo.environment
        env["GTA6_SUB_BUNDLED"] = "1"
        env["GTA6_SUB_DATA"] = root.path
        p.environment = env
        let log = root.appendingPathComponent("download.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: log) {
            p.standardOutput = handle
            p.standardError = handle
        }
        do { try p.run() } catch { completion("启动下载失败：\(error.localizedDescription)"); return }
        completion("")
    }

    func stop() {
        process?.terminate()
        process = nil
        startingSince = nil
        onStateChange?()
    }
}

// MARK: - 应用

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var windows: [NSWindow] = []
    var views: [HUDView] = []
    let poller = Poller()
    var statusItem: NSStatusItem?
    let store = SettingsStore()
    private var signalSources: [DispatchSourceSignal] = []
    lazy var settingsWindow: SettingsWindowController = {
        let controller = SettingsWindowController(store: store)
        return controller
    }()

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        HostRunner.shared.stop()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store.debugLog("applicationShouldTerminate dirty=\(store.hasUnsaved())")
        guard store.hasUnsaved() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "有未保存的设置"
        alert.informativeText = "直接退出会丢失这次的改动。"
        alert.addButton(withTitle: "保存并退出")
        alert.addButton(withTitle: "不保存")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            store.saveNow()
            return .terminateNow
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 只允许一个浮层实例：两个实例叠在一起会出现"两层字幕"
        if let id = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0 != NSRunningApplication.current }
            if let running = others.first {
                running.activate(options: [])   // 已经有实例在跑：让新的直接退出，避免叠层
                exit(0)
            }
        }
        // 只对这个 app 生效：滚动条按需出现，不常驻
        UserDefaults.standard.set("Automatic", forKey: "AppleShowScrollBars")
        let registered = Typeface.registerAll()
        subcapLog("fonts: registered=\(registered) loaded=\(Typeface.loaded) files=\(Typeface.fontFiles())")
        let s = OverlaySettings.shared
        s.load(force: true)
        Typeface.hanOverride = s.hanFamily              // 读盘之后才能拿到用户选的字体族
        Typeface.latinOverride = s.latinFamily
        subcapLog("font.resolve han=\(Typeface.font("中文字幕", size: 12).fontName) "
                  + "latin=\(Typeface.font("Subtitle", size: 12).fontName) "
                  + "override=\(Typeface.hanOverride.isEmpty ? "auto" : Typeface.hanOverride)/"
                  + "\(Typeface.latinOverride.isEmpty ? "auto" : Typeface.latinOverride)")
        if s.editMode {                       // 上次异常退出残留：开机不该直接进调整模式
            s.editMode = false
            s.save()
        }
        store.syncFromSettings()
        store.debugLog("startup dirty=\(store.hasUnsaved())")
        if !FileManager.default.fileExists(atPath: OverlaySettings.file.path) { s.save() }
        buildWindows()
        poller.views = views
        poller.start()
        NotificationCenter.default.addObserver(forName: .enterEditMode, object: nil, queue: .main) { [weak self] _ in
            self?.enterEditMode()
        }
        if OverlaySettings.shared.acceptedNotice < 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.showNotice(markSeen: true)
            }
        }

        // 启动阶段不 fork：GUI 进程在 launch 回调里 fork 会和窗口服务器互相等死
        if HostRunner.shared.available {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                subcapLog("autostart: available=\(HostRunner.shared.available) running=\(HostRunner.shared.running)")
                guard !HostRunner.shared.running else { return }
                HostRunner.shared.start { message in
                    if let message { subcapLog("autostart: 失败 \(message)") }
                }
            }
        }
        HostRunner.shared.onStateChange = { [weak self] in self?.makeStatusItem() }
        HostRunner.shared.onAccessBlocked = { [weak self] detail in
            DispatchQueue.main.async {
                self?.store.debugLog("host blocked: \(detail)")
                self?.makeStatusItem()
            }
        }
        HostRunner.shared.onLibraryMissing = { [weak self] in
            DispatchQueue.main.async { self?.promptDownloadLibraries() }
        }
        // 调试用：SUBCAP_OPEN_SETTINGS=1 直接停在设置的数据页
        if ENV["SUBCAP_OPEN_SETTINGS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.openDataSettings()
            }
        }
        EditModeSync.fire = { [weak self] in self?.syncEditMode() }
        Resync.fire = { [weak self] in self?.store.syncFromSettings() }
        SettingsUIRefresh.fire = {}
        Redraw.fire = { [weak self] in
            guard let self else { return }
            self.syncScreens()
            self.syncEditMode()
            self.views.forEach {
                $0.layer?.opacity = Float(OverlaySettings.shared.opacity)
                $0.needsDisplay = true
            }
        }
        makeStatusItem()
        syncEditMode()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, OverlaySettings.shared.editMode {     // ESC
                OverlaySettings.shared.editMode = false
                OverlaySettings.shared.save()
                Redraw.fire()
                return nil
            }
            return event
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, OverlaySettings.shared.enabled else { return }
            self.windows.forEach { $0.orderFrontRegardless() }
        }
        if DBG { NSLog("GTA6SubHUD 启动，字体 %@ / %@，端口 %@", Typeface.han, Typeface.latin, PORTS.joined(separator: ",")) }
    }

    // MARK: 首次启动声明

    private struct NoticeView: View {
        var onClose: (Bool) -> Void          // true = 点了「项目声明」

        private let lead = "SubCap 是 Veyra-LocalizationPlus 的 macOS 封装版本。"
        private let bullets = [
            "识别层与识别库来自上游（fork 自 Veyra-NRVideo）",
            "本项目为上游仓库的 macOS 浮层实现：音频采集、透明浮层、设置面板、识别库下载",
            "不做实时机器翻译，只显示识别库里已有的翻译；除下载识别库外全程离线",
            "不含游戏本体、游戏音频或任何破解内容",
        ]
        private let footer = "Grand Theft Auto、Rockstar Games 等名称与商标归其各自所有者，本项目为非官方第三方工具，与其无关联。"

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("关于 SubCap")
                            .font(.system(size: 15, weight: .semibold))
                        Text("版本 " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(lead)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 9) {
                    ForEach(bullets, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text("•").font(.system(size: 12)).foregroundStyle(.tertiary)
                            Text(line)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Divider()

                Text(footer)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Spacer()
                    Button("项目声明") { onClose(true) }
                        .controlSize(.large)
                    Button("知道了") { onClose(false) }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 18)
            .frame(width: 520, alignment: .leading)
            .background(.regularMaterial)
        }
    }

    func showNotice(markSeen: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                              styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.level = .floating
        var openedDeclaration = false
        let view = NoticeView { wantsDeclaration in
            openedDeclaration = wantsDeclaration
            NSApp.stopModal()
        }
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)      // 去掉多余的大额头
        window.center()
        NSApp.runModal(for: window)
        window.orderOut(nil)
        if openedDeclaration,
           let url = URL(string: "https://github.com/mackereldace/Capture-Subtitle/blob/main/DECLARATION.md") {
            NSWorkspace.shared.open(url)
        }
        if markSeen {
            OverlaySettings.shared.acceptedNotice = 1
            OverlaySettings.shared.save()
        }
    }

    // MARK: 首次启动：没有识别库就引导下载

    private func promptDownloadLibraries() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "还没有识别库"
        alert.informativeText = "显示字幕需要离线声纹库。电台 + 歌曲约 120 MB，从上游 GitHub Releases 下载并逐个校验 SHA-256。\n\n当前位置：\(OverlaySettings.dataRoot.path)"
        alert.addButton(withTitle: "下载（约 120 MB）")
        alert.addButton(withTitle: "打开设置")
        alert.addButton(withTitle: "稍后")
        switch alert.runModal() {
        case .alertFirstButtonReturn: startFirstDownload()
        case .alertSecondButtonReturn: settingsWindow.show()
        default: break
        }
    }

    private func startFirstDownload() {
        HostRunner.shared.download("light") { error in
            if !error.isEmpty {
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = "下载没有启动"
                    alert.informativeText = error
                    alert.runModal()
                }
                return
            }
            // 轮询等下载完成，然后自动起宿主
            func poll(_ tries: Int) {
                let manifest = OverlaySettings.dataRoot.appendingPathComponent("GameSub/resources.json")
                if FileManager.default.fileExists(atPath: manifest.path) {
                    HostRunner.shared.stop()
                    HostRunner.shared.start { _ in }
                    self.makeStatusItem()
                    return
                }
                guard tries > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { poll(tries - 1) }   // 自身递归，无需 self
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { poll(300) }
        }
    }

    private var handles: [(Block, NSWindow)] = []
    private var doneHandle: NSWindow?

    /// 抓手窗口只在这些矩形上存在，落在它上面的点击不会传给桌面
    func syncEditMode() {
        let editing = OverlaySettings.shared.editMode
        if !editing {
            handles.forEach { $0.1.orderOut(nil) }
            handles.removeAll()
            doneHandle?.orderOut(nil)
            doneHandle = nil
            return
        }
        if handles.isEmpty { buildHandles() }
        layoutHandles()
    }

    /// 普通窗口会被 constrainFrameRect 拽回屏幕内，拖动幅度大时会“回弹到中间”
    final class FreeWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private func makeHandleWindow() -> NSWindow {
        let w = FreeWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.ignoresMouseEvents = false
        return w
    }

    private func buildHandles() {
        guard let main = windows.first, let view = views.first else { return }
        for block in Block.allCases {
            let w = makeHandleWindow()
            let handle = EditHandleView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            handle.onDown = { [weak self] point in
                guard let self, let view = self.views.first, let main = self.windows.first else { return }
                view.beginEdit(at: self.viewPoint(point, main))
                self.layoutHandles()
            }
            handle.onDrag = { [weak self] point in
                guard let self, let view = self.views.first, let main = self.windows.first else { return }
                view.continueEdit(at: self.viewPoint(point, main))
                self.layoutHandles()
            }
            handle.onUp = { [weak self] in
                guard let self, let view = self.views.first else { return }
                view.endEdit()
                self.layoutHandles()
            }
            w.contentView = handle
            w.orderFrontRegardless()
            handles.append((block, w))
        }
        let done = makeHandleWindow()
        let doneView = EditHandleView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        doneView.onDown = { [weak self] _ in
            OverlaySettings.shared.editMode = false
            OverlaySettings.shared.save()
            Redraw.fire()
        }
        done.contentView = doneView
        done.orderFrontRegardless()
        doneHandle = done
        _ = main
        _ = view
    }

    private func viewPoint(_ screen: NSPoint, _ main: NSWindow) -> NSPoint {
        NSPoint(x: screen.x - main.frame.minX, y: main.frame.maxY - screen.y)
    }

    private func layoutHandles() {
        guard let main = windows.first, let view = views.first, OverlaySettings.shared.editMode else { return }
        for (block, window) in handles {
            let rect = view.current(block)
            let origin = NSPoint(x: main.frame.minX + rect.minX,
                                 y: main.frame.maxY - rect.maxY)
            window.setFrame(NSRect(origin: origin, size: rect.size), display: false)
            window.orderFrontRegardless()          // 卡片重绘后可能把把手压下去，每次重排都提到最前
        }
        let pill = view.doneRect
        doneHandle?.setFrame(NSRect(x: main.frame.minX + pill.minX,
                                   y: main.frame.maxY - pill.maxY,
                                   width: pill.width, height: pill.height), display: false)
    }

    private var builtScreenIndex = -2

    func syncScreens() {
        let wanted = OverlaySettings.shared.screenIndex
        guard wanted != builtScreenIndex else { return }
        builtScreenIndex = wanted
        buildWindows()
        poller.views = views
        syncEditMode()
    }

    func buildWindows() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll(); views.removeAll()
        let wanted = OverlaySettings.shared.screenIndex
        let screens = (wanted >= 0 && wanted < NSScreen.screens.count) ? [NSScreen.screens[wanted]] : NSScreen.screens
        for screen in screens {
            let frame = screen.visibleFrame
            let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = .screenSaver
            w.ignoresMouseEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let v = HUDView(frame: NSRect(origin: .zero, size: frame.size))
            v.layer?.opacity = Float(OverlaySettings.shared.opacity)
            w.contentView = v
            w.orderFrontRegardless()
            windows.append(w); views.append(v)
        }
    }

    func makeStatusItem() {
        if let old = statusItem { NSStatusBar.system.removeStatusItem(old); statusItem = nil }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let icon = StatusIcon.make() {
            item.button?.image = icon
            item.button?.imagePosition = .imageOnly
        } else {
            item.button?.title = "字"
        }
        let menu = NSMenu()
        // 权限没给的时候，第一眼就要看见这一条
        if DiskAccess.lastKnownDenied {
            menu.addItem(withTitle: "⚠︎ 识别库需要授权…", action: #selector(showAccessAlert), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        // 识别
        if HostRunner.shared.available {
            let title = HostRunner.shared.running ? "停止识别"
                      : (HostRunner.shared.busy ? "识别：启动中…" : "启动识别")
            menu.addItem(withTitle: title, action: #selector(toggleHost), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }

        // 画面
        menu.addItem(withTitle: OverlaySettings.shared.enabled ? "隐藏浮层" : "显示浮层",
                     action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(.separator())

        // 设置（按 macOS 习惯放在退出上方）
        menu.addItem(withTitle: "关于 SubCap", action: #selector(aboutSubCap), keyEquivalent: "").target = self
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出", action: #selector(quit), keyEquivalent: "").target = self

        item.menu = menu
        statusItem = item
    }

    private var settingsWasVisible = false

    @objc func openSettings() { settingsWindow.show() }

    @objc func aboutSubCap() { showNotice(markSeen: false) }

    /// 不弹窗：直接开设置 → 数据，那里有「获取权限」按钮，点一下才会叫系统授权窗
    @objc func showAccessAlert() {
        openDataSettings()
    }

    func openDataSettings() {
        settingsWindow.show()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .openDataTab, object: nil)
        }
    }

    @objc func toggleHost() {
        if HostRunner.shared.running {
            HostRunner.shared.stop()
        } else if HostRunner.shared.busy {
            makeStatusItem()          // 正在启动，别重复 spawn，只刷新菜单
            return
        } else {
            HostRunner.shared.start { message in
                if let message {
                    let alert = NSAlert()
                    alert.messageText = "启动识别失败"
                    alert.informativeText = message
                    alert.runModal()
                }
            }
        }
        makeStatusItem()
    }

    /// 进入调整模式：主面板收起，只留调整条
    func enterEditMode() {
        settingsWasVisible = settingsWindow.isVisible
        settingsWindow.hide()
        OverlaySettings.shared.editMode = true
        OverlaySettings.shared.save()
        Redraw.fire()
        makeStatusItem()
    }

    /// 关闭调整条即「完成」：保存并退出
    func finishEditMode() {
        OverlaySettings.shared.editMode = false
        OverlaySettings.shared.save()
        Redraw.fire()
        if settingsWasVisible { settingsWindow.show() }
        settingsWasVisible = false
        makeStatusItem()
    }
    @objc func toggle() {
        OverlaySettings.shared.enabled.toggle()
        OverlaySettings.shared.save()
        Redraw.fire()
        makeStatusItem()                       // 菜单文字要跟着变成「显示浮层 / 隐藏浮层」
    }
    @objc func toggleEdit() {
        OverlaySettings.shared.editMode.toggle()
        OverlaySettings.shared.save()
        Redraw.fire()
    }
    @objc func toggleTest() {
        OverlaySettings.shared.testCard.toggle()
        OverlaySettings.shared.save()
        Redraw.fire()
        makeStatusItem()
    }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
