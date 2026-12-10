// 应用默认分区：把一个应用的一扇窗口指定到当前布局的一个区。键仍是 split.appZones.v1。
// 右栏如果已经上下拆分，可以分别放上半区和下半区。带鱼屏默认比例仍是 1:2:1（25/50/25）。
// 2.18 的记录没有 role / joinsStack：读出来是「最前面的窗口、不叠放」，同一个区后来的应用仍然跳过。
// 2.19：更细的窗口角色（第 n 扇、指定标题），以及 joinsStack 时把三扇及以上叠进同一个区。
// 没打开的应用不会被启动，任何应用都不会被退出。
import Foundation

enum AppZoneHalf: String, Codable, Equatable {
    case whole, top, bottom
    func text(en: Bool) -> String {
        switch self {
        case .whole: return en ? "the whole column" : "整栏"
        case .top: return en ? "the top half" : "上半区"
        case .bottom: return en ? "the bottom half" : "下半区"
        }
    }
}

struct AppZone: Codable, Equatable, Identifiable {
    var appKey: String
    var appName: String
    var displayUUID: String
    var displayName: String
    var column: Int
    var half: AppZoneHalf
    /// 缺省是最前面的窗口，这样 2.18 写下去的记录不用改。
    var role: WindowRole = .front
    /// 缺省不叠放。只有用户把另一扇窗口放进已经有人的区时才为 true。
    var joinsStack: Bool = false
    var id: String {
        let base = appKey + "@" + displayUUID
        if case .front = role { return base }
        return base + "#" + role.storage
    }

    private enum Keys: String, CodingKey {
        case appKey, appName, displayUUID, displayName, column, half, role, joinsStack
    }

    init(appKey: String, appName: String, displayUUID: String, displayName: String, column: Int, half: AppZoneHalf, role: WindowRole = .front, joinsStack: Bool = false) {
        self.appKey = appKey
        self.appName = appName
        self.displayUUID = displayUUID
        self.displayName = displayName
        self.column = column
        self.half = half
        self.role = role
        self.joinsStack = joinsStack
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        appKey = try c.decode(String.self, forKey: .appKey)
        appName = try c.decode(String.self, forKey: .appName)
        displayUUID = try c.decode(String.self, forKey: .displayUUID)
        displayName = try c.decode(String.self, forKey: .displayName)
        column = try c.decode(Int.self, forKey: .column)
        half = try c.decode(AppZoneHalf.self, forKey: .half)
        role = try c.decodeIfPresent(WindowRole.self, forKey: .role) ?? .front
        joinsStack = try c.decodeIfPresent(Bool.self, forKey: .joinsStack) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(appKey, forKey: .appKey)
        try c.encode(appName, forKey: .appName)
        try c.encode(displayUUID, forKey: .displayUUID)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(column, forKey: .column)
        try c.encode(half, forKey: .half)
        try c.encode(role, forKey: .role)
        try c.encode(joinsStack, forKey: .joinsStack)
    }
}

struct AppZoneStore {
    let d: UserDefaults
    static let key = "split.appZones.v1"
    init(_ d: UserDefaults = .standard) { self.d = d }
    func all() -> [AppZone] {
        guard let data = d.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([AppZone].self, from: data)) ?? []
    }
    @discardableResult func write(_ all: [AppZone]) -> Bool {
        guard let data = try? JSONEncoder().encode(all) else { return false }
        d.set(data, forKey: Self.key)
        return true
    }
    func forDisplay(_ uuid: String) -> [AppZone] { all().filter { $0.displayUUID == uuid } }
}

/// 常用应用。没在运行也可以先指定；应用时如果没打开就跳过，不会启动。
enum AppZoneCatalog {
    struct Suggestion: Equatable { var bundleID: String; var name: String }
    static let suggestions: [Suggestion] = [
        .init(bundleID: "com.apple.Safari", name: "Safari"),
        .init(bundleID: "com.google.Chrome", name: "Google Chrome"),
        .init(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        .init(bundleID: "com.brave.Browser", name: "Brave Browser"),
        .init(bundleID: "org.mozilla.firefox", name: "Firefox"),
        .init(bundleID: "company.thebrowser.Browser", name: "Arc"),
        .init(bundleID: "com.tencent.xinWeChat", name: "微信"),
        .init(bundleID: "com.tencent.qq", name: "QQ"),
        .init(bundleID: "ru.keepcoder.Telegram", name: "Telegram"),
        .init(bundleID: "com.tinyspeck.slackmacgap", name: "Slack"),
        .init(bundleID: "com.apple.finder", name: "访达"),
        .init(bundleID: "com.apple.mail", name: "邮件"),
        .init(bundleID: "com.apple.Notes", name: "备忘录"),
        .init(bundleID: "com.apple.Terminal", name: "终端"),
        .init(bundleID: "com.microsoft.VSCode", name: "Code"),
        .init(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
    ]
}

enum AppZoneSkip: Equatable {
    case appNotRunning(app: String)
    case noWindow(app: String)
    case displayMissing(app: String, display: String)
    case noLayout(app: String, display: String)
    case columnMissing(app: String, column: Int, columns: Int)
    case needsSplit(app: String, half: AppZoneHalf)
    case needsHalf(app: String)
    case zoneTaken(app: String, by: String, zone: String)
    case roleMissing(app: String, role: WindowRole)
    case notMovable(app: String)
    case windowClosed(app: String)

    func text(en: Bool) -> String {
        switch self {
        case .appNotRunning(let app):
            return en ? "\(app) is not running. It will not be launched, and no window was moved."
                : "「\(app)」没有在运行，不会启动它，也没有移动窗口。"
        case .noWindow(let app):
            return en ? "\(app) is running but has no movable window, so nothing was moved."
                : "「\(app)」在运行，但没有可移动的窗口，没有移动。"
        case .displayMissing(let app, let display):
            return en ? "\(app)'s default zone is on “\(display)”, which is not in the current arrangement, so the window was not moved."
                : "「\(app)」的默认区在「\(display)」上，这块屏幕不在当前排列里，没有移动。"
        case .noLayout(let app, let display):
            return en ? "\(display) has no split layout, so \(app) cannot be placed in a default zone."
                : "「\(display)」还没有分区布局，无法按默认区摆放「\(app)」。"
        case .columnMissing(let app, let column, let columns):
            return en ? "\(app) is assigned to column \(column), but the current layout has \(columns) column\(columns == 1 ? "" : "s"), so it was not moved."
                : "「\(app)」指定了第 \(column) 栏，当前布局只有 \(columns) 栏，没有移动。"
        case .needsSplit(let app, let half):
            return en ? "\(app) is assigned to \(half.text(en: true)) of a column that is not split top/bottom, so it was not moved."
                : "「\(app)」指定了这一栏的\(half.text(en: false))，但这一栏现在没有上下拆分，没有移动。"
        case .needsHalf(let app):
            return en ? "\(app) is assigned to the whole column, but that column is now split top/bottom. Choose the upper or lower half. The window was not moved."
                : "「\(app)」指定了整栏，但这一栏已经分成上下两区。请改成上方或下方后再应用，这次没有移动。"
        case .zoneTaken(let app, let by, let zone):
            return en ? "\(app) and \(by) are both assigned to “\(zone)”. This assignment does not join the stack, so \(app) was skipped."
                : "「\(app)」和「\(by)」都指定了「\(zone)」。这次指定没有加入叠放，已跳过「\(app)」。"
        case .roleMissing(let app, let role):
            return en ? "Can't find \(app)'s \(role.text(en: true)). A new window will not be opened, and nothing was moved."
                : "找不到「\(app)」的\(role.text(en: false))。不会新建窗口，也没有移动。"
        case .notMovable(let app):
            return en ? "\(app)'s window cannot be moved, so it was skipped."
                : "「\(app)」的窗口不可移动，已跳过。"
        case .windowClosed(let app):
            return en ? "\(app)'s window has closed, so it cannot be moved or undone."
                : "「\(app)」原来的窗口已经关闭，无法移动或撤销。"
        }
    }

    static var samples: [AppZoneSkip] {
        [.appNotRunning(app: "微信"), .noWindow(app: "Safari"), .displayMissing(app: "微信", display: "LG"),
         .noLayout(app: "微信", display: "内建显示器"), .columnMissing(app: "微信", column: 4, columns: 3),
         .needsSplit(app: "微信", half: .top), .needsHalf(app: "微信"),
         .zoneTaken(app: "Telegram", by: "微信", zone: "右侧 1/4 上方"),
         .roleMissing(app: "Chrome", role: .ordinal(2)),
         .notMovable(app: "微信"), .windowClosed(app: "备忘录")]
    }
}

struct AppZoneTarget: Equatable {
    var index: Int
    var column: Int
    var half: AppZoneHalf
    var name: String
    var rect: CGRect   // AX
}

enum AppZoneStructure: Equatable {
    case noLayout, columnMissing(columns: Int), needsSplit, needsHalf
    case ok(AppZoneTarget)
}

enum AppZonePlanner {
    /// 区序号 ↔ 栏 + 上/下。百分比变了但栏数和是否拆分没变，指定仍然有效。
    static func address(index: Int, columns: Int, rows: [[Int]]) -> (column: Int, half: AppZoneHalf)? {
        guard columns > 0, index >= 0 else { return nil }
        var cursor = 0
        for c in 0..<columns {
            let split = rows.indices.contains(c) && rows[c].count == 2
            if split {
                if index == cursor { return (c, .top) }
                if index == cursor + 1 { return (c, .bottom) }
                cursor += 2
            } else {
                if index == cursor { return (c, .whole) }
                cursor += 1
            }
        }
        return nil
    }

    static func resolve(column: Int, half: AppZoneHalf, prefs: SplitPrefs, display: SplitDisplay, primaryHeight: CGFloat) -> AppZoneStructure {
        guard let weights = prefs.weights(display.uuid), let zones = prefs.zones(display.uuid, in: display.visible) else { return .noLayout }
        let rows = prefs.rowPercents(display.uuid)
        let names = SplitNames.names(columns: SplitNames.columns(weights: weights), rows: rows)
        guard names.count == zones.count else { return .noLayout }
        guard weights.indices.contains(column) else { return .columnMissing(columns: weights.count) }
        var cursor = 0
        for c in weights.indices {
            let split = rows.indices.contains(c) && rows[c].count == 2
            if c == column {
                let index: Int
                if split {
                    if half == .whole { return .needsHalf }
                    index = half == .bottom ? cursor + 1 : cursor
                } else {
                    if half != .whole { return .needsSplit }
                    index = cursor
                }
                guard zones.indices.contains(index), names.indices.contains(index) else { return .noLayout }
                let ax = SplitLayout.toAX(zones[index], primaryHeight: primaryHeight)
                return .ok(AppZoneTarget(index: index, column: c, half: half, name: names[index], rect: ax))
            }
            cursor += split ? 2 : 1
        }
        return .columnMissing(columns: weights.count)
    }

    struct Step: Equatable {
        enum Action: Equatable {
            case move(windowID: UInt32, rect: CGRect, zone: String, extraWindows: Int)
            case skip(AppZoneSkip)
        }
        var app: String
        var appKey: String
        var action: Action
        var role: WindowRole = .front
        var stackSlot: Int = 0
        var sharesZone: Bool = false
        var zoneIndex: Int = -1
        var displayUUID: String = ""
        var isMove: Bool { if case .move = action { return true }; return false }
    }

    /// 默认仍是一区一窗：没有 joinsStack 的后来者跳过。joinsStack 的窗口叠进同一个矩形。
    /// 角色对不上时跳过，不新建窗口。同一应用没被指定的其余窗口保持不动。
    static func plan(assignments: [AppZone], display: SplitDisplay, prefs: SplitPrefs, primaryHeight: CGFloat, live: [LiveWindow]) -> [Step] {
        var usedZones: [Int: String] = [:]
        var slotByZone: [Int: Int] = [:]
        var usedWindows: Set<UInt32> = []
        var steps: [Step] = []
        let onDisplay = assignments.filter { $0.displayUUID == display.uuid }
        for zone in onDisplay {
            let structure = resolve(column: zone.column, half: zone.half, prefs: prefs, display: display, primaryHeight: primaryHeight)
            func skipped(_ reason: AppZoneSkip) {
                steps.append(Step(app: zone.appName, appKey: zone.appKey, action: .skip(reason), role: zone.role, displayUUID: display.uuid))
            }
            switch structure {
            case .noLayout:
                skipped(.noLayout(app: zone.appName, display: display.name))
            case .columnMissing(let n):
                skipped(.columnMissing(app: zone.appName, column: zone.column + 1, columns: n))
            case .needsSplit:
                skipped(.needsSplit(app: zone.appName, half: zone.half))
            case .needsHalf:
                skipped(.needsHalf(app: zone.appName))
            case .ok(let target):
                if let owner = usedZones[target.index], !zone.joinsStack {
                    skipped(.zoneTaken(app: zone.appName, by: owner, zone: target.name))
                    continue
                }
                guard let window = WindowRoleMatch.pick(zone.role, appKey: zone.appKey, live: live, used: usedWindows) else {
                    let running = live.contains { $0.appKey == zone.appKey }
                    if !running {
                        skipped(.appNotRunning(app: zone.appName))
                    } else if case .front = zone.role {
                        skipped(.noWindow(app: zone.appName))
                    } else {
                        skipped(.roleMissing(app: zone.appName, role: zone.role))
                    }
                    continue
                }
                let slot = slotByZone[target.index] ?? 0
                slotByZone[target.index] = slot + 1
                if usedZones[target.index] == nil { usedZones[target.index] = zone.appName }
                usedWindows.insert(window.id)
                let sharing = zone.joinsStack && (slot > 0 || onDisplay.contains { other in
                    other.id != zone.id && other.joinsStack && other.column == zone.column && other.half == zone.half
                })
                steps.append(Step(app: zone.appName, appKey: zone.appKey,
                                  action: .move(windowID: window.id, rect: target.rect, zone: target.name, extraWindows: 0),
                                  role: zone.role, stackSlot: slot, sharesZone: sharing, zoneIndex: target.index, displayUUID: display.uuid))
            }
        }
        let movedIDs = Set(steps.compactMap { step -> UInt32? in
            if case .move(let id, _, _, _) = step.action { return id }
            return nil
        })
        for index in steps.indices {
            guard case .move(let id, let rect, let zone, _) = steps[index].action else { continue }
            let key = steps[index].appKey
            let extra = live.filter { $0.appKey == key && !movedIDs.contains($0.id) }.count
            steps[index].action = .move(windowID: id, rect: rect, zone: zone, extraWindows: extra)
            if steps[index].sharesZone {
                let companions = steps.filter { $0.sharesZone && $0.zoneIndex == steps[index].zoneIndex && $0.displayUUID == steps[index].displayUUID && $0.isMove }.count
                steps[index].sharesZone = companions >= 2
            }
        }
        return steps
    }

    /// 指定在其他屏幕上的应用：当前这块屏幕的计划不包含它们。单独说明「不在这块屏幕」。
    static func planAll(assignments: [AppZone], displays: [SplitDisplay], prefs: SplitPrefs, primaryHeight: CGFloat, live: [LiveWindow]) -> [Step] {
        var steps: [Step] = []
        let ids = Set(assignments.map(\.displayUUID))
        for uuid in ids {
            guard let display = displays.first(where: { $0.uuid == uuid }) else {
                for zone in assignments where zone.displayUUID == uuid {
                    steps.append(Step(app: zone.appName, appKey: zone.appKey, action: .skip(.displayMissing(app: zone.appName, display: zone.displayName))))
                }
                continue
            }
            steps.append(contentsOf: plan(assignments: assignments, display: display, prefs: prefs, primaryHeight: primaryHeight, live: live))
        }
        return steps
    }

    static func summary(_ steps: [Step], en: Bool) -> String {
        let moves = steps.filter(\.isMove).count
        let skips = steps.count - moves
        if en { return "\(moves) window\(moves == 1 ? "" : "s") will move, \(skips) item\(skips == 1 ? "" : "s") will be skipped. Nothing moves until you confirm. Apps that are not open will not be launched." }
        return "将移动 \(moves) 个窗口，跳过 \(skips) 项。确认后才会移动。没打开的应用不会被启动。"
    }

    static func stepLine(_ step: Step, en: Bool) -> String {
        switch step.action {
        case .skip(let s): return s.text(en: en)
        case .move(_, _, let zone, let extra):
            var line = en ? "\(step.app) will move to “\(zone)”." : "将把「\(step.app)」放到「\(zone)」。"
            if step.role != .front {
                line += en ? " This is \(step.role.text(en: true))." : "这一扇是\(step.role.text(en: false))。"
            }
            if step.sharesZone {
                line += en
                    ? " It shares this zone with other windows. Move to the left edge of the zone and the icon rail slides out."
                    : "它和同一区里的其他窗口叠在一起。移到这个区的左缘，图标条会滑出来。"
            }
            if extra > 0 {
                line += en
                    ? " \(extra) other window\(extra == 1 ? "" : "s") of this app \(extra == 1 ? "stays" : "stay") where \(extra == 1 ? "it is" : "they are")."
                    : "同一应用另外 \(extra) 个没有指定的窗口保持不动。"
            }
            return line
        }
    }
}

@MainActor
enum AppZoneApply {
    static func apply(steps: [AppZonePlanner.Step], mover: WorkWindowMoving, raise: ((UInt32) -> Bool)? = nil) -> (moved: [WorkMoved], skipped: [AppZoneSkip], undo: [WorkUndoItem], lines: [String]) {
        var moved: [WorkMoved] = []
        var skipped: [AppZoneSkip] = []
        var undo: [WorkUndoItem] = []
        var lines: [String] = []
        let en = L.en
        for step in steps {
            switch step.action {
            case .skip(let s):
                skipped.append(s)
                lines.append(s.text(en: en))
            case .move(let id, let rect, let zone, let extra):
                guard let before = mover.currentFrame(id: id) else {
                    let s = AppZoneSkip.windowClosed(app: step.app)
                    skipped.append(s); lines.append(s.text(en: en)); continue
                }
                guard let after = mover.move(id: id, to: rect) else {
                    let s = AppZoneSkip.notMovable(app: step.app)
                    skipped.append(s); lines.append(s.text(en: en)); continue
                }
                let kind = SplitLayout.classify(target: rect, actual: after)
                if kind == .notMovable {
                    let s = AppZoneSkip.notMovable(app: step.app)
                    skipped.append(s); lines.append(s.text(en: en)); continue
                }
                undo.append(WorkUndoItem(id: id, frame: before, app: step.app, title: ""))
                moved.append(WorkMoved(id: id, app: step.app, title: "", from: before, to: after, limited: kind == .sizeLimited))
                if kind == .sizeLimited {
                    lines.append(en
                        ? "Moved \(step.app) toward “\(zone)”, but the window did not resize to the zone (the app limits its size)."
                        : "已把「\(step.app)」移到「\(zone)」，但窗口没有缩到这个区的大小（尺寸受应用限制）。")
                } else {
                    lines.append(en ? "Moved \(step.app) to “\(zone)”." : "已把「\(step.app)」放到「\(zone)」。")
                }
                if step.sharesZone {
                    lines.append(en
                        ? "\(step.app) shares “\(zone)” with other windows. Move to the left edge and the icon rail slides out."
                        : "「\(step.app)」和同一区里的其他窗口叠在「\(zone)」。移到左缘，图标条会滑出来。")
                }
                if extra > 0 {
                    lines.append(en
                        ? "\(extra) other window\(extra == 1 ? "" : "s") of \(step.app) stayed put."
                        : "「\(step.app)」另外 \(extra) 个没有指定的窗口保持不动。")
                }
            }
        }
        if let raise {
            var seen = Set<String>()
            for step in steps where step.sharesZone && step.stackSlot == 0 {
                guard case .move(let id, _, _, _) = step.action else { continue }
                let key = step.displayUUID + "#" + String(step.zoneIndex)
                guard seen.insert(key).inserted else { continue }
                _ = raise(id)
            }
        }
        if !undo.isEmpty { lines.append(en ? "You can undo this move." : "这次移动可以撤销。") }
        return (moved, skipped, undo, lines)
    }
}
