// 2.18 工作模式：把当前选中的窗口位置和大小存成命名布局。
// 恢复前必须先预览。屏幕排列或应用变了，能放的照放，每一项跳过都写明原因。
// 只移动已经打开、且当时被选中的窗口：不启动应用，不退出应用（包括强制退出）。
// 窗口移动、保存、删除、重命名都可以撤销。
import AppKit
import ApplicationServices

/// 界面语言：跟随系统；测试可强制中文或英文。新功能的用户可见句子都走这里或 `text(en:)`。
enum L {
    private static let forceBox = LockedBox<Bool?>(nil)
    static var forceEnglish: Bool? {
        get { forceBox.value }
        set { forceBox.value = newValue }
    }
    static var en: Bool {
        if let force = forceBox.value { return force }
        return Locale.preferredLanguages.first?.hasPrefix("en") == true
    }
    static func text(_ zh: String, _ en: String) -> String { self.en ? en : zh }
}

/// 一块已经打开的普通窗口。`appKey` 优先用 bundle id；没有 bundle id 时用「name:应用名」，避免靠进程号认错。
struct LiveWindow: Equatable, Identifiable {
    var id: UInt32
    var pid: pid_t
    var appKey: String
    var appName: String
    var title: String
    var frame: CGRect   // AX 坐标：主屏左上原点、y 向下
    var displayUUID: String
    static func key(bundleID: String, appName: String) -> String {
        let b = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !b.isEmpty { return b }
        let n = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "" : "name:" + n
    }
}

@MainActor protocol WorkWindowListing { func liveWindows() -> [LiveWindow] }
@MainActor protocol WorkWindowMoving {
    func currentFrame(id: UInt32) -> CGRect?
    /// 读回失败或窗口已关闭返回 nil。不可移动时返回移动前的矩形（调用方用 classify 判断）。
    func move(id: UInt32, to frame: CGRect) -> CGRect?
}

// MARK: - 保存的布局

struct WorkDisplayStamp: Codable, Equatable {
    var uuid: String
    var name: String
    var width: Double
    var height: Double
    var axX: Double
    var axY: Double
}

struct WorkSlot: Codable, Equatable {
    var appKey: String
    var appName: String
    var title: String
    var displayUUID: String
    var displayName: String
    /// 相对该显示器可用区域左上角（AX）
    var relX: Double
    var relY: Double
    var width: Double
    var height: Double
}

struct WorkLayout: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var savedAt: Date
    var displays: [WorkDisplayStamp]
    var windows: [WorkSlot]
}

enum WorkSaveError: Error, Equatable {
    case emptyName, nameTooLong, duplicateName(String), noneSelected, noDisplay(String)
    func text(en: Bool) -> String {
        switch self {
        case .emptyName: return en ? "Enter a name before saving. Nothing was saved." : "先写一个名字再保存。这次没有保存。"
        case .nameTooLong: return en ? "Use 40 characters or fewer. Nothing was saved." : "名字请控制在 40 个字以内。这次没有保存。"
        case .duplicateName(let n): return en ? "A layout named “\(n)” already exists. Nothing was saved." : "已经有名为「\(n)」的工作模式。这次没有保存。"
        case .noneSelected: return en ? "Select at least one open window. Nothing was saved, and no app was launched." : "至少选一个已经打开的窗口。这次没有保存，也不会为此启动应用。"
        case .noDisplay(let n): return en ? "“\(n)” is not on a known display, so the layout was not saved." : "「\(n)」不在任何已知显示器上，这次没有保存。"
        }
    }
}

enum WorkSkip: Equatable {
    case appNotRunning(app: String, title: String)
    case windowNotFound(app: String, title: String)
    case ambiguousWindow(app: String, title: String, emptyTitle: Bool)
    case alreadyClaimed(app: String, title: String)
    case displayMissing(app: String, title: String, display: String)
    case frameDoesNotFit(app: String, title: String, display: String, saved: String, now: String)
    case notMovable(app: String, title: String)
    case windowClosed(app: String, title: String)

    func text(en: Bool) -> String {
        switch self {
        case .appNotRunning(let app, _):
            return en
                ? "\(app) is not running, so this item was skipped. It will not be launched."
                : "「\(app)」没有在运行，这一项跳过。不会为了恢复去启动它。"
        case .windowNotFound(let app, let title):
            let quoted = title.isEmpty ? (en ? "the saved window" : "当时的窗口") : (en ? "the window “\(title)”" : "窗口「\(title)」")
            return en
                ? "Can't find \(app)'s \(quoted). It may have closed or the title changed. A new window will not be opened."
                : "找不到「\(app)」保存时的\(quoted)。窗口可能已关闭或标题已变，不会新建窗口。"
        case .ambiguousWindow(let app, let title, let empty):
            if empty {
                return en
                    ? "\(app) was saved without a window title and now has several windows, so it is not clear which one to move. This item was skipped."
                    : "「\(app)」保存时没有窗口标题，而且现在开着多个窗口，无法确定要移动哪一个，这一项跳过。"
            }
            return en
                ? "\(app) has more than one window titled “\(title)”, so it is not clear which one to move. This item was skipped."
                : "「\(app)」有多个标题为「\(title)」的窗口，无法确定要移动哪一个，这一项跳过。"
        case .alreadyClaimed(let app, let title):
            let quoted = title.isEmpty ? (en ? "window" : "窗口") : (en ? "window “\(title)”" : "窗口「\(title)」")
            return en
                ? "\(app)'s \(quoted) is already matched to another saved item, so it will not be moved twice."
                : "「\(app)」的\(quoted)已经对应到另一条记录，不会把同一个窗口移动两次。"
        case .displayMissing(let app, _, let display):
            return en
                ? "\(app) was on “\(display)” when this layout was saved. That display is not in the current arrangement, so the window was not moved."
                : "保存时「\(app)」在显示器「\(display)」上。这块屏幕不在当前排列里，没有移动。"
        case .frameDoesNotFit(let app, _, let display, let saved, let now):
            return en
                ? "\(app)'s saved position on “\(display)” does not fit the current usable area (saved \(saved), now \(now)), so it was not moved."
                : "「\(app)」在「\(display)」上的位置放不进现在的可用区域（保存时 \(saved)，现在 \(now)），没有移动。"
        case .notMovable(let app, _):
            return en
                ? "\(app)'s window cannot be moved, so this item was skipped."
                : "「\(app)」的窗口不可移动，这一项跳过。"
        case .windowClosed(let app, _):
            return en
                ? "\(app)'s window has closed, so it cannot be moved or undone."
                : "「\(app)」原来的窗口已经关闭，无法移动或撤销。"
        }
    }

    /// 自检用：每种原因一条，中英都必须有字且不相同
    static var samples: [WorkSkip] {
        [.appNotRunning(app: "微信", title: ""),
         .windowNotFound(app: "Safari", title: "Inbox"),
         .ambiguousWindow(app: "Chrome", title: "GitHub", emptyTitle: false),
         .ambiguousWindow(app: "访达", title: "", emptyTitle: true),
         .alreadyClaimed(app: "Chrome", title: "GitHub"),
         .displayMissing(app: "Chrome", title: "", display: "LG UltraFine"),
         .frameDoesNotFit(app: "Chrome", title: "", display: "内建显示器", saved: "1728×1079", now: "1440×875"),
         .notMovable(app: "微信", title: ""),
         .windowClosed(app: "备忘录", title: "")]
    }
}

enum WorkStep: Equatable {
    case move(windowID: UInt32, app: String, title: String, display: String, rect: CGRect)
    case skip(WorkSkip)
    var isMove: Bool { if case .move = self { return true }; return false }
}

struct WorkPlan: Equatable {
    var layoutID: UUID
    var layoutName: String
    var steps: [WorkStep]
    var movable: Int { steps.filter(\.isMove).count }
    func summary(en: Bool) -> String {
        let skip = steps.count - movable
        if en { return "\(movable) window\(movable == 1 ? "" : "s") will move, \(skip) item\(skip == 1 ? "" : "s") will be skipped. Nothing moves until you confirm." }
        return "将移动 \(movable) 个窗口，跳过 \(skip) 项。确认后才会移动。"
    }
}

enum WorkPlanner {
    static let fitTolerance: CGFloat = 2

    static func axVisible(_ d: SplitDisplay, primaryHeight: CGFloat) -> CGRect {
        SplitLayout.toAX(d.visible, primaryHeight: primaryHeight)
    }

    static func fits(_ frame: CGRect, in visible: CGRect, tol: CGFloat = fitTolerance) -> Bool {
        frame.width > 1 && frame.height > 1
            && frame.minX >= visible.minX - tol && frame.minY >= visible.minY - tol
            && frame.maxX <= visible.maxX + tol && frame.maxY <= visible.maxY + tol
    }

    static func capture(name: String, selected: Set<UInt32>, live: [LiveWindow], displays: [SplitDisplay], primaryHeight: CGFloat, now: Date, id: UUID = UUID(), existingNames: [String] = []) -> Result<WorkLayout, WorkSaveError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.emptyName) }
        if trimmed.count > 40 { return .failure(.nameTooLong) }
        if existingNames.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) { return .failure(.duplicateName(trimmed)) }
        let chosen = live.filter { selected.contains($0.id) }
        if chosen.isEmpty { return .failure(.noneSelected) }
        let stamps: [WorkDisplayStamp] = displays.map { d in
            let ax = axVisible(d, primaryHeight: primaryHeight)
            return WorkDisplayStamp(uuid: d.uuid, name: d.name, width: ax.width, height: ax.height, axX: ax.minX, axY: ax.minY)
        }
        var slots: [WorkSlot] = []
        for w in chosen {
            guard let stamp = stamps.first(where: { $0.uuid == w.displayUUID }) else { return .failure(.noDisplay(w.appName)) }
            slots.append(WorkSlot(appKey: w.appKey, appName: w.appName, title: w.title, displayUUID: stamp.uuid, displayName: stamp.name,
                                  relX: w.frame.minX - stamp.axX, relY: w.frame.minY - stamp.axY, width: w.frame.width, height: w.frame.height))
        }
        return .success(WorkLayout(id: id, name: trimmed, savedAt: now, displays: stamps, windows: slots))
    }

    /// 只读：不移动窗口。同一个真实窗口只匹配一次。
    static func plan(layout: WorkLayout, displays: [SplitDisplay], primaryHeight: CGFloat, live: [LiveWindow]) -> WorkPlan {
        let ax = displays.map { ($0, axVisible($0, primaryHeight: primaryHeight)) }
        var used: Set<UInt32> = []
        var steps: [WorkStep] = []
        for slot in layout.windows {
            guard let disp = ax.first(where: { $0.0.uuid == slot.displayUUID }) else {
                steps.append(.skip(.displayMissing(app: slot.appName, title: slot.title, display: slot.displayName)))
                continue
            }
            let visible = disp.1
            let dest = CGRect(x: visible.minX + slot.relX, y: visible.minY + slot.relY, width: slot.width, height: slot.height)
            if !fits(dest, in: visible) {
                let saved = layout.displays.first { $0.uuid == slot.displayUUID }
                let savedText = saved.map { "\(Int($0.width.rounded()))×\(Int($0.height.rounded()))" } ?? "?"
                let nowText = "\(Int(visible.width.rounded()))×\(Int(visible.height.rounded()))"
                steps.append(.skip(.frameDoesNotFit(app: slot.appName, title: slot.title, display: disp.0.name, saved: savedText, now: nowText)))
                continue
            }
            let same = live.filter { $0.appKey == slot.appKey }
            if same.isEmpty {
                steps.append(.skip(.appNotRunning(app: slot.appName, title: slot.title)))
                continue
            }
            let pool = same.filter { !used.contains($0.id) }
            let matches: [LiveWindow]
            if slot.title.isEmpty {
                if pool.count != 1 {
                    steps.append(.skip(pool.isEmpty && !same.isEmpty
                        ? .alreadyClaimed(app: slot.appName, title: "")
                        : .ambiguousWindow(app: slot.appName, title: "", emptyTitle: true)))
                    continue
                }
                matches = pool
            } else {
                let titled = pool.filter { $0.title == slot.title }
                if titled.isEmpty {
                    let anyTitle = same.contains { $0.title == slot.title }
                    steps.append(.skip(anyTitle ? .alreadyClaimed(app: slot.appName, title: slot.title) : .windowNotFound(app: slot.appName, title: slot.title)))
                    continue
                }
                if titled.count > 1 {
                    steps.append(.skip(.ambiguousWindow(app: slot.appName, title: slot.title, emptyTitle: false)))
                    continue
                }
                matches = titled
            }
            let hit = matches[0]
            used.insert(hit.id)
            steps.append(.move(windowID: hit.id, app: slot.appName, title: slot.title, display: disp.0.name, rect: dest))
        }
        return WorkPlan(layoutID: layout.id, layoutName: layout.name, steps: steps)
    }
}

struct WorkMoved: Equatable {
    var id: UInt32
    var app: String
    var title: String
    var from: CGRect
    var to: CGRect
    var limited: Bool
}

struct WorkUndoItem: Equatable {
    var id: UInt32
    var frame: CGRect
    var app: String
    var title: String
}

struct WorkOutcome: Equatable {
    var moved: [WorkMoved]
    var skipped: [WorkSkip]
    var undo: [WorkUndoItem]
    func summary(en: Bool) -> String {
        var parts: [String] = []
        if moved.isEmpty && skipped.isEmpty {
            parts.append(en ? "Nothing to restore." : "没有需要恢复的窗口。")
        }
        for m in moved {
            if m.limited {
                parts.append(en
                    ? "Moved \(m.app) toward its saved position, but the window did not resize to the saved size (the app limits its size)."
                    : "已把「\(m.app)」移向保存的位置，但窗口没有缩到当时的大小（尺寸受应用限制）。")
            } else {
                parts.append(en ? "Moved \(m.app)\(m.title.isEmpty ? "" : " “\(m.title)”")." : "已把「\(m.app)」\(m.title.isEmpty ? "" : "「\(m.title)」")移到保存的位置。")
            }
        }
        parts.append(contentsOf: skipped.map { $0.text(en: en) })
        if !undo.isEmpty { parts.append(en ? "You can undo this move." : "这次移动可以撤销。") }
        return parts.joined(separator: en ? " " : "")
    }
}

@MainActor
enum WorkApply {
    /// 按已经生成的计划移动。计划本身不移动；调用方必须先把预览给用户看过。
    static func apply(plan: WorkPlan, mover: WorkWindowMoving) -> WorkOutcome {
        var moved: [WorkMoved] = []
        var skipped: [WorkSkip] = []
        var undo: [WorkUndoItem] = []
        for step in plan.steps {
            switch step {
            case .skip(let s): skipped.append(s)
            case .move(let id, let app, let title, _, let rect):
                guard let before = mover.currentFrame(id: id) else { skipped.append(.windowClosed(app: app, title: title)); continue }
                guard let after = mover.move(id: id, to: rect) else { skipped.append(.notMovable(app: app, title: title)); continue }
                let kind = SplitLayout.classify(target: rect, actual: after)
                if kind == .notMovable { skipped.append(.notMovable(app: app, title: title)); continue }
                undo.append(WorkUndoItem(id: id, frame: before, app: app, title: title))
                moved.append(WorkMoved(id: id, app: app, title: title, from: before, to: after, limited: kind == .sizeLimited))
            }
        }
        return WorkOutcome(moved: moved, skipped: skipped, undo: undo)
    }

    static func undo(_ items: [WorkUndoItem], mover: WorkWindowMoving) -> (restored: [String], skipped: [WorkSkip]) {
        var restored: [String] = []
        var skipped: [WorkSkip] = []
        for item in items {
            guard mover.currentFrame(id: item.id) != nil else { skipped.append(.windowClosed(app: item.app, title: item.title)); continue }
            guard let after = mover.move(id: item.id, to: item.frame) else { skipped.append(.notMovable(app: item.app, title: item.title)); continue }
            if SplitLayout.classify(target: item.frame, actual: after) == .notMovable {
                skipped.append(.notMovable(app: item.app, title: item.title)); continue
            }
            restored.append(item.app)
        }
        return (restored, skipped)
    }

    static func undoSummary(restored: [String], skipped: [WorkSkip], en: Bool) -> String {
        var parts: [String] = []
        if restored.isEmpty {
            parts.append(en ? "Nothing was moved back." : "没有窗口被移回。")
        } else {
            let names = restored.joined(separator: en ? ", " : "、")
            parts.append(en ? "Moved back: \(names)." : "已移回：\(names)。")
        }
        parts.append(contentsOf: skipped.map { $0.text(en: en) })
        return parts.joined(separator: en ? " " : "")
    }
}

struct WorkStore {
    let d: UserDefaults
    static let key = "work.layouts.v1"
    init(_ d: UserDefaults = .standard) { self.d = d }
    func layouts() -> [WorkLayout] {
        guard let data = d.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([WorkLayout].self, from: data)) ?? []
    }
    func layout(_ id: UUID) -> WorkLayout? { layouts().first { $0.id == id } }
    @discardableResult func write(_ all: [WorkLayout]) -> Bool {
        guard let data = try? JSONEncoder().encode(all) else { return false }
        d.set(data, forKey: Self.key)
        return true
    }
}

// MARK: - 系统窗口（只读列举 + 按缓存的 AX 元素移动；没有启动或退出入口）

@MainActor
final class SystemWorkWindows: WorkWindowListing, WorkWindowMoving, ZoneWindowRaising, ZoneAppActivating {
    static let shared = SystemWorkWindows()
    private var ax: [UInt32: AXUIElement] = [:]

    func liveWindows() -> [LiveWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let apps = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        let trusted = AXIsProcessTrusted()
        var axByPID: [pid_t: [AXUIElement]] = [:]
        var out: [LiveWindow] = []
        var handles: [UInt32: AXUIElement] = [:]
        for raw in info {
            guard (raw[kCGWindowLayer as String] as? Int) == 0 else { continue }
            guard let pidNum = raw[kCGWindowOwnerPID as String] as? NSNumber ?? (raw[kCGWindowOwnerPID as String] as? Int).map({ NSNumber(value: $0) }) else { continue }
            let pid = pid_t(pidNum.int32Value)
            guard pid > 0, pid != getpid() else { continue }
            guard let bounds = raw[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width > 40, frame.height > 40 else { continue }
            guard let idNum = raw[kCGWindowNumber as String] as? NSNumber ?? (raw[kCGWindowNumber as String] as? Int).map({ NSNumber(value: $0) }) else { continue }
            let id = idNum.uint32Value
            let app = apps[pid]
            if let app, app.activationPolicy != .regular { continue }
            var title = raw[kCGWindowName as String] as? String ?? ""
            if trusted {
                let elements = axByPID[pid] ?? Self.standardWindows(pid)
                axByPID[pid] = elements
                if let match = Self.match(elements, title: title, frame: frame) {
                    handles[id] = match
                    if title.isEmpty { title = Self.axTitle(match) }
                }
            }
            let name = app?.localizedName ?? (raw[kCGWindowOwnerName as String] as? String ?? "")
            let key = LiveWindow.key(bundleID: app?.bundleIdentifier ?? "", appName: name)
            guard !key.isEmpty else { continue }
            let display = SplitController.shared.display(for: frame)?.uuid ?? ""
            out.append(LiveWindow(id: id, pid: pid, appKey: key, appName: name.isEmpty ? key : name, title: title, frame: frame, displayUUID: display))
        }
        ax = handles
        return out
    }

    func currentFrame(id: UInt32) -> CGRect? { ax[id].flatMap(Self.axFrame) }

    /// 只激活已经在跑的进程。`processIdentifier` 对不上就返回 nil，不会启动。
    /// 微信和 QQ 不吃单独的 AXRaise：应用不在前面时，窗口仍留在当前应用后面。
    func activate(pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid(), let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if app.isHidden { app.unhide() }
        let appEl = AXUIElementCreateApplication(pid)
        let frontmost = AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
        let activated = app.activate(options: [.activateIgnoringOtherApps])
        return frontmost || activated
    }

    /// 窗口元素还在就返回 true。AXRaise 的状态码不算失败：有的应用会报错，但仍会在激活之后露出这扇窗口。
    /// 接着把这扇标成主窗口，避免同一个应用里另一扇被带到前面。
    func raise(id: UInt32) -> Bool {
        if ax[id] == nil { _ = liveWindows() }
        guard let el = ax[id] else { return false }
        _ = AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return true
    }
    func move(id: UInt32, to frame: CGRect) -> CGRect? {
        guard let el = ax[id] else { return nil }
        var pt = frame.origin, sz = frame.size
        if let pv = AXValueCreate(.cgPoint, &pt) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, pv) }
        if let sv = AXValueCreate(.cgSize, &sz) { AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sv) }
        if let pv = AXValueCreate(.cgPoint, &pt) { AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, pv) }
        return Self.axFrame(el)
    }

    private static func standardWindows(_ pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var ws: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ws) == .success, let arr = ws as? [AXUIElement] else { return [] }
        return arr.filter { w in
            var s: CFTypeRef?
            return AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &s) == .success && (s as? String) == (kAXStandardWindowSubrole as String)
        }
    }
    private static func axTitle(_ w: AXUIElement) -> String {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &v) == .success else { return "" }
        return v as? String ?? ""
    }
    private static func axFrame(_ w: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?; var pt = CGPoint.zero, sz = CGSize.zero
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success,
              AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    /// 标题一致优先；否则取中心点最近且差距在 12pt 内的标准窗口
    private static func match(_ elements: [AXUIElement], title: String, frame: CGRect) -> AXUIElement? {
        let titled = title.isEmpty ? [] : elements.filter { axTitle($0) == title }
        let pool = titled.isEmpty ? elements : titled
        var best: (AXUIElement, CGFloat)?
        for el in pool {
            guard let f = axFrame(el) else { continue }
            let dx = f.midX - frame.midX, dy = f.midY - frame.midY
            let dist = (dx * dx + dy * dy).squareRoot()
            if dist > 12, titled.isEmpty { continue }
            if best == nil || dist < best!.1 { best = (el, dist) }
        }
        return best?.0
    }
}
