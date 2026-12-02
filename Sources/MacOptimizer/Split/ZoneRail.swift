// 2.19.2：叠放区左侧的竖排图标。平时藏着，指针到了左缘才滑出来。
// 不盖住窗口左上角的关闭、最小化、缩放按钮。程序坞也藏在屏幕左边时，最左一格的热区往里让一点。
// 图标顺序按第一次看见的先后，后来的窗口加在末尾，不跟着前后关系重排。
import AppKit

enum DockAutoHide {
    /// 测试可强制「程序坞自动隐藏在左边」。不写系统设置。
    static var leftOverride: Bool?
    static var hidesOnLeft: Bool {
        if let leftOverride { return leftOverride }
        let dock = UserDefaults(suiteName: "com.apple.dock")
        return dock?.bool(forKey: "autohide") == true && dock?.string(forKey: "orientation") == "left"
    }
}

enum ZoneAppIcon {
    static func image(appKey: String) -> NSImage {
        let generic = NSImage(named: NSImage.applicationIconName) ?? NSImage()
        guard !appKey.isEmpty, !appKey.hasPrefix("name:") else { return generic }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appKey) else { return generic }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

enum ZoneRailLayout {
    static let icon: CGFloat = 24
    static let hit: CGFloat = 36
    static let width: CGFloat = 44
    /// 左上角红黄绿按钮大约占标题栏这一截。图标条从它下面开始。
    static let trafficClearance: CGFloat = 40
    static let trafficWidth: CGFloat = 78
    static let trafficHeight: CGFloat = 32
    /// 程序坞藏在左边时，最左一格的热区再往里让，避免和屏幕边缘抢指针。
    static let dockClearance: CGFloat = 16
    static let hotThickness: CGFloat = 8
    static let showDelay: TimeInterval = 0.15
    static let hideDelay: TimeInterval = 0.5
    static let edgeInset: CGFloat = 4

    static func trafficLights(in zone: CGRect) -> CGRect {
        CGRect(x: zone.minX, y: zone.minY, width: min(trafficWidth, zone.width), height: min(trafficHeight, zone.height))
    }

    /// 竖条贴在区的左缘，并从红黄绿按钮下面开始。坐标与分区矩形相同（AX：y 向下）。
    static func rail(in zone: CGRect) -> CGRect {
        let y = zone.minY + trafficClearance
        let height = max(0, zone.maxY - edgeInset - y)
        let w = min(width, max(0, zone.width - edgeInset * 2))
        return CGRect(x: zone.minX + edgeInset, y: y, width: w, height: height)
    }

    static func clearsTrafficLights(_ zone: CGRect) -> Bool {
        let lights = trafficLights(in: zone)
        return lights.width > 1 && lights.height > 1 && !rail(in: zone).intersects(lights)
    }

    static func isOnLeftNotBottom(_ zone: CGRect) -> Bool {
        let r = rail(in: zone)
        return r.width > 1 && r.height > r.width
            && r.minX <= zone.minX + edgeInset + 0.5
            && r.maxX < zone.midX
            && r.minY >= zone.minY + trafficClearance - 0.5
            && r.maxY <= zone.maxY + 0.5
    }

    static func isLeftmost(_ zone: CGRect, among tiles: [ZoneTile], displayUUID: String) -> Bool {
        let xs = tiles.filter { $0.displayUUID == displayUUID }.map(\.rect.minX)
        guard let left = xs.min() else { return false }
        return abs(zone.minX - left) < 1
    }

    static func hotEdge(in zone: CGRect, leftmost: Bool, dockAutoHidesOnLeft: Bool) -> CGRect {
        let inset: CGFloat = (leftmost && dockAutoHidesOnLeft) ? dockClearance : 0
        return CGRect(x: zone.minX + inset, y: zone.minY, width: hotThickness, height: zone.height)
    }
}

enum ZoneRailOrder {
    /// 已有的图标保持原来的位置，新窗口加在末尾。不用窗口的前后关系重排。
    static func merge(previous: [ZoneTab], fresh: [ZoneTab]) -> [ZoneTab] {
        var byID = Dictionary(uniqueKeysWithValues: fresh.map { ($0.windowID, $0) })
        var out: [ZoneTab] = []
        for old in previous {
            if let tab = byID.removeValue(forKey: old.windowID) { out.append(tab) }
        }
        for tab in fresh where byID[tab.windowID] != nil {
            out.append(tab)
            byID[tab.windowID] = nil
        }
        return out
    }
}

/// 指针在热区或已经滑出的图标条上才算「还在」。离开后要过 hideDelay 才藏起来。
struct ZoneRailClock: Equatable {
    var shownID: String?
    var showID: String?
    var showTime: TimeInterval?
    var hideID: String?
    var hideTime: TimeInterval?

    mutating func pointer(hit: String?, at t: TimeInterval, showDelay: TimeInterval = ZoneRailLayout.showDelay, hideDelay: TimeInterval = ZoneRailLayout.hideDelay) {
        flush(t)
        if let hit {
            hideID = nil
            hideTime = nil
            if shownID == hit {
                showID = nil
                showTime = nil
                return
            }
            if shownID != nil { shownID = nil }
            if showID != hit {
                showID = hit
                showTime = t + showDelay
            }
            flush(t)
        } else if shownID != nil {
            showID = nil
            showTime = nil
            if hideTime == nil {
                hideID = shownID
                hideTime = t + hideDelay
            }
        } else {
            showID = nil
            showTime = nil
            hideID = nil
            hideTime = nil
        }
    }

    mutating func flush(_ t: TimeInterval) {
        if let id = showID, let when = showTime, t >= when {
            shownID = id
            showID = nil
            showTime = nil
        }
        if let id = hideID, let when = hideTime, t >= when, showID == nil {
            if shownID == id { shownID = nil }
            hideID = nil
            hideTime = nil
        }
    }

    var nextTime: TimeInterval? { [showTime, hideTime].compactMap { $0 }.min() }
}

enum ZoneRailHover {
    static func hit(_ point: CGPoint, stacks: [ZoneStack], tiles: [ZoneTile], dockAutoHidesOnLeft: Bool, shownID: String?) -> String? {
        for stack in stacks where stack.tabs.count >= 2 {
            let leftmost = ZoneRailLayout.isLeftmost(stack.rect, among: tiles, displayUUID: stack.displayUUID)
            let hot = ZoneRailLayout.hotEdge(in: stack.rect, leftmost: leftmost, dockAutoHidesOnLeft: dockAutoHidesOnLeft)
            if hot.contains(point) { return stack.id }
            if shownID == stack.id, ZoneRailLayout.rail(in: stack.rect).contains(point) { return stack.id }
        }
        return nil
    }
}
