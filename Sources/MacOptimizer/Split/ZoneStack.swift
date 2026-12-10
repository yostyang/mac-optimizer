// 2.19：同一个区可以叠放多个窗口，底部标签只负责把其中一个切到前面。
// 分区矩形仍来自现有布局（带鱼屏默认 1:2:1，即 25/50/25；右栏上下拆分不变）。
// 叠放不启动应用，也不退出任何应用。
import CoreGraphics
import Darwin
import Foundation

enum WindowRole: Equatable, Codable {
    case front
    case ordinal(Int)
    case title(String)

    private enum Kind: String, Codable { case front, ordinal, title }
    private enum Keys: String, CodingKey { case kind, index, title }

    var storage: String {
        switch self {
        case .front: return "front"
        case .ordinal(let n): return "n\(max(0, n))"
        case .title(let t): return "t" + t.replacingOccurrences(of: "#", with: "")
        }
    }

    func text(en: Bool) -> String {
        switch self {
        case .front: return en ? "the front window" : "最前面的窗口"
        case .ordinal(let n): return en ? "window \(n + 1)" : "第 \(n + 1) 个窗口"
        case .title(let t):
            if t.isEmpty { return en ? "the untitled window" : "未命名窗口" }
            return en ? "the window “\(t)”" : "窗口「\(t)」"
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .front: self = .front
        case .ordinal: self = .ordinal(try c.decode(Int.self, forKey: .index))
        case .title: self = .title(try c.decode(String.self, forKey: .title))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .front:
            try c.encode(Kind.front, forKey: .kind)
        case .ordinal(let n):
            try c.encode(Kind.ordinal, forKey: .kind)
            try c.encode(n, forKey: .index)
        case .title(let t):
            try c.encode(Kind.title, forKey: .kind)
            try c.encode(t, forKey: .title)
        }
    }
}

/// 把一个应用的某扇窗口认出来。认不到就返回 nil，调用方跳过，不新建窗口。
enum WindowRoleMatch {
    static func pick(_ role: WindowRole, appKey: String, live: [LiveWindow], used: Set<UInt32>) -> LiveWindow? {
        // 保持系统列出的顺序：最前面的窗口仍是列表里的第一扇，和 2.18 一样。
        let mine = live.filter { $0.appKey == appKey }
        switch role {
        case .front:
            return mine.first { !used.contains($0.id) }
        case .ordinal(let n):
            guard mine.indices.contains(n), !used.contains(mine[n].id) else { return nil }
            return mine[n]
        case .title(let title):
            return mine.first { $0.title == title && !used.contains($0.id) }
        }
    }
}

/// 同一个应用里，最前面那扇以外的窗口。界面用普通按钮列出来，和「zone.row」同一层，不再套一层辅助功能容器。
struct ZoneExtraWindow: Equatable, Identifiable {
    var id: UInt32
    var ordinal: Int
    var title: String
    var role: WindowRole
    func label(en: Bool) -> String { title.isEmpty ? role.text(en: en) : title }
}

enum ZoneWindowRoles {
    static func extras(_ windows: [LiveWindow], appKey: String) -> [ZoneExtraWindow] {
        windows.filter { $0.appKey == appKey }.enumerated().compactMap { ordinal, win in
            guard ordinal > 0 else { return nil }
            let role: WindowRole = win.title.isEmpty ? .ordinal(ordinal) : .title(win.title)
            return ZoneExtraWindow(id: win.id, ordinal: ordinal, title: win.title, role: role)
        }
    }
}

struct ZoneTab: Equatable, Identifiable {
    var windowID: UInt32
    var appKey: String
    var app: String
    var title: String
    var role: WindowRole
    var id: UInt32 { windowID }

    func label(en: Bool) -> String {
        if title.isEmpty { return app }
        return app + " · " + title
    }
}

struct ZoneStack: Equatable, Identifiable {
    var displayUUID: String
    var zoneIndex: Int
    var zoneName: String
    var rect: CGRect
    var tabs: [ZoneTab]
    var selectedID: UInt32
    var id: String { displayUUID + "#" + String(zoneIndex) }

    func selecting(_ windowID: UInt32) -> ZoneStack? {
        guard tabs.contains(where: { $0.windowID == windowID }) else { return nil }
        var copy = self
        copy.selectedID = windowID
        return copy
    }
}

enum ZoneStackBuilder {
    /// 只为已经叠了至少两个窗口的区生成标签。顺序按 stackSlot，默认选中最前面的一个。
    static func stacks(from steps: [AppZonePlanner.Step], live: [LiveWindow]) -> [ZoneStack] {
        struct Item {
            var slot: Int
            var zoneIndex: Int
            var displayUUID: String
            var zone: String
            var rect: CGRect
            var windowID: UInt32
            var appKey: String
            var app: String
            var role: WindowRole
        }
        var items: [Item] = []
        for step in steps where step.sharesZone {
            guard case .move(let id, let rect, let zone, _) = step.action else { continue }
            items.append(Item(slot: step.stackSlot, zoneIndex: step.zoneIndex, displayUUID: step.displayUUID, zone: zone, rect: rect, windowID: id, appKey: step.appKey, app: step.app, role: step.role))
        }
        let keys = items.map { $0.displayUUID + "#" + String($0.zoneIndex) }
        var seen: [String] = []
        for key in keys where !seen.contains(key) { seen.append(key) }
        var out: [ZoneStack] = []
        for key in seen {
            let group = items.filter { $0.displayUUID + "#" + String($0.zoneIndex) == key }.sorted { $0.slot < $1.slot }
            guard group.count >= 2, let first = group.first else { continue }
            let tabs: [ZoneTab] = group.map { item in
                let title = live.first { $0.id == item.windowID }?.title ?? ""
                return ZoneTab(windowID: item.windowID, appKey: item.appKey, app: item.app, title: title, role: item.role)
            }
            guard let selected = tabs.first?.windowID else { continue }
            out.append(ZoneStack(displayUUID: first.displayUUID, zoneIndex: first.zoneIndex, zoneName: first.zone, rect: first.rect, tabs: tabs, selectedID: selected))
        }
        return out
    }
}

enum ZoneTabLayout {
    static let height: CGFloat = 32
    /// 标签条贴在区的底边内侧。坐标与分区矩形相同（AX：y 向下）。
    static func bar(in zone: CGRect) -> CGRect {
        let inset: CGFloat = 8
        let width = max(0, zone.width - inset * 2)
        return CGRect(x: zone.minX + inset, y: zone.maxY - height - 6, width: width, height: height)
    }
    static func staysInside(_ zone: CGRect) -> Bool {
        let b = bar(in: zone)
        return b.width > 1 && b.minX >= zone.minX && b.maxX <= zone.maxX + 0.5 && b.minY >= zone.minY && b.maxY <= zone.maxY + 0.5
    }
}

/// 切换标签只指出要提到前面的那扇窗口。不产生启动或退出。
enum ZoneTabSwitch {
    static func windowToRaise(_ windowID: UInt32, in stack: ZoneStack) -> UInt32? {
        stack.tabs.contains { $0.windowID == windowID } ? windowID : nil
    }
}

@MainActor protocol ZoneWindowRaising: AnyObject {
    /// 把已经打开的窗口提到前面。窗口不在了就返回 false。不得启动或退出应用。
    /// AXRaise 被接受不等于窗口已经压过别的应用。微信和 QQ 还要先激活那个已在运行的进程。
    func raise(id: UInt32) -> Bool
}

@MainActor protocol ZoneAppActivating: AnyObject {
    /// 把已经在运行的应用带到前面。进程不在了返回 false。不得启动新进程，也不得退出。
    func activate(pid: pid_t) -> Bool
}

/// 点图标时先激活应用，再 raise 那一扇窗口。只 raise 的话，微信和 QQ 会留在当前应用后面。
enum ZoneFrontSequence {
    @discardableResult
    static func bring(id: UInt32, pid: pid_t, raise: (UInt32) -> Bool, activate: ((pid_t) -> Bool)?) -> Bool {
        if pid > 0 {
            _ = activate?(pid)
        }
        return raise(id)
    }
}
