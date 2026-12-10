// 2.19.2：叠放区左侧的竖排图标。平时藏着，指针到了左缘才滑出来。
// 2.19.3：图标条在左缘垂直居中，位置不跟着点击或前后变化跳动。热区够宽、铺满整条左缘，第一次经过就会出现。
// 不盖住窗口左上角的关闭、最小化、缩放按钮。程序坞也藏在屏幕左边时，最左一格的热区往里让一点，但仍然好点中。
// 图标顺序按第一次看见的先后，后来的窗口加在末尾，不跟着前后关系重排。
import AppKit

@MainActor
enum DockAutoHide {
    /// 测试可强制「程序坞自动隐藏在左边」。不写系统设置。
    static var leftOverride: Bool?
    static var hidesOnLeft: Bool {
        if let leftOverride { return leftOverride }
        let dock = UserDefaults(suiteName: "com.apple.dock")
        return dock?.bool(forKey: "autohide") == true && dock?.string(forKey: "orientation") == "left"
    }
}

@MainActor
enum ZoneAppIcon {
    private static var cache: [String: NSImage] = [:]
    private static let maxEntries = 128

    static func image(appKey: String) -> NSImage {
        let generic = NSImage(named: NSImage.applicationIconName) ?? NSImage()
        guard !appKey.isEmpty, !appKey.hasPrefix("name:") else { return generic }
        if let hit = cache[appKey] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appKey) else { return generic }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        if cache.count >= maxEntries { cache.removeAll(keepingCapacity: true) }
        cache[appKey] = icon
        return icon
    }

    static func clearCache() { cache.removeAll() }
}

enum ZoneRailLayout {
    static let icon: CGFloat = 24
    static let hit: CGFloat = 36
    static let width: CGFloat = 44
    /// 左上角红黄绿按钮大约占标题栏这一截。居中的图标条若压到它，就只下移到刚好避开。
    static let trafficClearance: CGFloat = 40
    static let trafficWidth: CGFloat = 78
    static let trafficHeight: CGFloat = 32
    /// 程序坞藏在左边时，最左一格的热区再往里让，避免和屏幕边缘抢指针。热区本身仍然够宽。
    static let dockClearance: CGFloat = 16
    /// 铺满格子的整条左缘，大约一枚图标那么宽，快速划过也不会漏掉。
    static let hotThickness: CGFloat = 44
    /// 第一次进入就出现。藏起来仍稍等，避免指针刚离开就闪掉。
    static let showDelay: TimeInterval = 0
    static let hideDelay: TimeInterval = 0.45
    static let edgeInset: CGFloat = 4
    static let iconSpacing: CGFloat = 4

    static func trafficLights(in zone: CGRect) -> CGRect {
        CGRect(x: zone.minX, y: zone.minY, width: min(trafficWidth, zone.width), height: min(trafficHeight, zone.height))
    }

    /// 图标条本身的高度：只包住图标，不拉满整条边。只跟窗口个数有关，跟谁在前面无关。
    static func contentHeight(tabCount: Int) -> CGFloat {
        let n = CGFloat(max(1, tabCount))
        return edgeInset * 2 + n * hit + max(0, n - 1) * iconSpacing
    }

    /// 竖条贴在区的左缘，并在格子里垂直居中。若会盖住红黄绿按钮，就下移到刚好避开，然后停在那里。
    /// 坐标与分区矩形相同（AX：y 向下）。
    static func rail(in zone: CGRect, tabCount: Int = 2) -> CGRect {
        let natural = contentHeight(tabCount: tabCount)
        let bottom = zone.maxY - edgeInset
        let h = min(natural, max(0, bottom - zone.minY))
        let lights = trafficLights(in: zone)
        var y = zone.midY - h / 2
        if y < lights.maxY { y = lights.maxY }
        if y + h > bottom { y = bottom - h }
        if y < zone.minY { y = zone.minY }
        if y < lights.maxY, lights.maxY + h <= bottom { y = lights.maxY }
        let w = min(width, max(0, zone.width - edgeInset * 2))
        return CGRect(x: zone.minX + edgeInset, y: y, width: w, height: max(0, h))
    }

    static func clearsTrafficLights(_ zone: CGRect) -> Bool {
        let lights = trafficLights(in: zone)
        return lights.width > 1 && lights.height > 1 && !rail(in: zone).intersects(lights)
    }

    static func isOnLeftNotBottom(_ zone: CGRect, tabCount: Int = 2) -> Bool {
        let r = rail(in: zone, tabCount: tabCount)
        return r.width > 1 && r.height + 0.5 >= min(contentHeight(tabCount: tabCount), zone.height - edgeInset * 2)
            && r.minX <= zone.minX + edgeInset + 0.5
            && r.maxX < zone.midX
            && r.maxY <= zone.maxY + 0.5
            && r.height + 8 < zone.height
    }

    /// 普通高度的格子里，图标条的中心和格子中心对齐。盖住红黄绿按钮时改为贴在按钮下面。
    static func isVerticallyCentered(_ zone: CGRect, tabCount: Int = 2) -> Bool {
        let r = rail(in: zone, tabCount: tabCount)
        let lights = trafficLights(in: zone)
        guard isOnLeftNotBottom(zone, tabCount: tabCount), !r.intersects(lights) else { return false }
        let centered = abs(r.midY - zone.midY) < 1
        let nudged = r.minY + 0.5 >= lights.maxY && r.minY <= lights.maxY + 1
        return centered || nudged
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
    /// 从区外划到区内、采样点本身没落在热区里，也算第一次经过。离开时终点在外面则不算还停在热区上。
    static func crosses(_ rect: CGRect, from a: CGPoint, to b: CGPoint) -> Bool {
        if rect.contains(a) || rect.contains(b) { return true }
        let corners = [
            (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)),
            (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY)),
        ]
        return corners.contains { segmentsCross(a, b, $0.0, $0.1) }
    }

    private static func segmentsCross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func cross(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        let c1 = cross(a, b, c), c2 = cross(a, b, d), c3 = cross(c, d, a), c4 = cross(c, d, b)
        return c1 * c2 < 0 && c3 * c4 < 0
    }

    static func hit(_ point: CGPoint, from previous: CGPoint? = nil, stacks: [ZoneStack], tiles: [ZoneTile], dockAutoHidesOnLeft: Bool, shownID: String?) -> String? {
        for stack in stacks where stack.tabs.count >= 2 {
            let leftmost = ZoneRailLayout.isLeftmost(stack.rect, among: tiles, displayUUID: stack.displayUUID)
            let hot = ZoneRailLayout.hotEdge(in: stack.rect, leftmost: leftmost, dockAutoHidesOnLeft: dockAutoHidesOnLeft)
            let rail = ZoneRailLayout.rail(in: stack.rect, tabCount: stack.tabs.count)
            if hot.contains(point) || (shownID == stack.id && rail.contains(point)) { return stack.id }
            if let previous, !hot.contains(previous), crosses(hot, from: previous, to: point) { return stack.id }
        }
        return nil
    }
}
