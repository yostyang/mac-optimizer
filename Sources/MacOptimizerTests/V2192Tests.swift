// 2.19.2：左侧竖排图标，平时藏着，指针到左缘才滑出。顺序固定，不盖住红黄绿按钮。
import AppKit
import SwiftUI

@MainActor
enum V2192Tests {
    static func tests() {
        typealias T = MOTests
        let keep = L.forceEnglish
        let keepDock = DockAutoHide.leftOverride
        L.forceEnglish = false
        DockAutoHide.leftOverride = false
        defer { L.forceEnglish = keep; DockAutoHide.leftOverride = keepDock }

        T.sec("2.19.2 图标条在左侧，不盖住红黄绿按钮，也不贴在底边")
        T.check(ZoneRailLayout.icon == 24 && ZoneRailLayout.hit == 36, "图标约 24pt，可点区域约 36pt")
        let zone = CGRect(x: 1080, y: 40, width: 340, height: 420)
        let rail = ZoneRailLayout.rail(in: zone)
        T.check(ZoneRailLayout.clearsTrafficLights(zone), "图标条不压住左上角的关闭、最小化、缩放")
        T.check(ZoneRailLayout.isVerticallyCentered(zone), "图标条在左缘垂直居中", "\(rail)")
        T.check(ZoneRailLayout.rail(in: zone, tabCount: 2) == rail, "同样的窗口个数，位置不再变")
        let three = ZoneRailLayout.rail(in: zone, tabCount: 3)
        T.check(three.height > rail.height && abs(three.midY - zone.midY) < 1, "窗口变多时按新高度重新居中一次")
        let tight = CGRect(x: 0, y: 0, width: 400, height: 300)
        let nudged = ZoneRailLayout.rail(in: tight, tabCount: 6)
        T.check(ZoneRailLayout.isVerticallyCentered(tight, tabCount: 6) && nudged.minY + 0.5 >= ZoneRailLayout.trafficLights(in: tight).maxY, "居中会盖住红黄绿按钮时，只下移到刚好避开")
        T.check(nudged == ZoneRailLayout.rail(in: tight, tabCount: 6), "下移之后就停在那里，不会每次再算一次不同的位置")
        let leftHot = ZoneRailLayout.hotEdge(in: zone, leftmost: true, dockAutoHidesOnLeft: false)
        let leftDock = ZoneRailLayout.hotEdge(in: zone, leftmost: true, dockAutoHidesOnLeft: true)
        let other = CGRect(x: 400, y: 40, width: 340, height: 420)
        let otherDock = ZoneRailLayout.hotEdge(in: other, leftmost: false, dockAutoHidesOnLeft: true)
        T.check(leftHot.minX == zone.minX && leftDock.minX == zone.minX + ZoneRailLayout.dockClearance, "程序坞藏在左边时，最左一格的热区往里让")
        T.check(leftHot.width >= 36 && leftHot.height == zone.height && leftDock.width >= 36 && leftDock.height == zone.height, "热区铺满左缘，并且够宽，一次就能划到")
        T.check(otherDock.minX == other.minX && otherDock.height == other.height, "其他区的热区仍贴着自己的左缘")
        T.check(!leftDock.contains(CGPoint(x: zone.minX + 1, y: zone.midY)) && leftDock.contains(CGPoint(x: leftDock.midX, y: zone.midY)), "屏幕边缘留给程序坞，热区本身仍然好点中")

        let screen = SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        let suite = "mo.v2192.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        let prefs = SplitPrefs(ud)
        prefs.setCustom([25, 50, 25], for: "M")
        prefs.setRowPercents([50, 50], column: 2, for: "M")
        let tiles = ZoneTiles.current(displays: [screen], prefs: prefs, primaryHeight: 900)
        let upper = tiles.first { $0.name == "右侧 1/4 上方" }!
        let left = tiles[0]
        T.check(ZoneRailLayout.isLeftmost(left.rect, among: tiles, displayUUID: "M") && !ZoneRailLayout.isLeftmost(upper.rect, among: tiles, displayUUID: "M"), "只有最左边的格子需要给程序坞让路")

        T.sec("2.19.2 平时藏着，指针到左缘才出现，离开后再藏")
        let world = FakeWorkWorld()
        world.add(LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: upper.rect, displayUUID: "M"))
        world.add(LiveWindow(id: 2, pid: 12, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: upper.rect, displayUUID: "M"))
        let c = WorkController(listing: world, mover: world, defaults: ud)
        c.screensProvider = { FakeScreens([screen], 900) }
        c.prefsProvider = { prefs }
        let shown = c.refreshObservedTabs()
        T.check(shown.count == 1 && c.railShownID == nil && world.moves.isEmpty && world.windows.count == 2, "两扇窗口占住同一格时图标条准备好，但先藏着")
        let hot = ZoneRailLayout.hotEdge(in: upper.rect, leftmost: false, dockAutoHidesOnLeft: false)
        let outside = CGPoint(x: upper.rect.minX - 80, y: upper.rect.midY)
        let past = CGPoint(x: hot.maxX + 30, y: upper.rect.midY)
        T.check(!hot.contains(outside) && !hot.contains(past) && ZoneRailHover.crosses(hot, from: outside, to: past), "一次划过热区，采样点可以落在热区两边")
        c.notePointer(outside, now: 0)
        T.check(c.railShownID == nil, "还没碰到左缘时藏着")
        c.notePointer(past, from: outside, now: 0)
        T.check(c.railShownID == shown[0].id, "第一次划过左缘就出现，不用再试")
        let onRail = ZoneRailLayout.rail(in: upper.rect)
        c.notePointer(CGPoint(x: onRail.midX, y: onRail.midY), now: 1)
        T.check(c.railShownID == shown[0].id, "指针还在图标条上时不收起")
        c.notePointer(CGPoint(x: upper.rect.midX, y: upper.rect.midY), now: 2)
        T.check(c.railShownID == shown[0].id, "刚离开时先留着")
        c.notePointer(CGPoint(x: upper.rect.midX, y: upper.rect.midY), now: 2 + ZoneRailLayout.hideDelay)
        T.check(c.railShownID == nil && world.moves.isEmpty, "离开热区和图标条之后才藏起来，窗口没有移动")

        T.sec("2.19.2 图标顺序固定，高亮跟着最前面的窗口")
        let before = c.stacks[0].tabs.map(\.windowID)
        world.windows = [world.windows[1], world.windows[0]]
        let flipped = c.refreshObservedTabs()
        T.check(flipped[0].tabs.map(\.windowID) == before && flipped[0].selectedID == 2, "前后关系变了也不重排，高亮改到现在最前面的那一扇", "\(flipped[0].tabs.map(\.windowID)) 选中 \(flipped[0].selectedID)")
        world.add(LiveWindow(id: 3, pid: 13, appKey: "com.apple.Notes", appName: "备忘录", title: "购物", frame: upper.rect, displayUUID: "M"))
        let added = c.refreshObservedTabs()
        T.check(added[0].tabs.map(\.windowID) == before + [3], "新窗口加在末尾")
        let raised = world.raised.count
        let frames = world.frames
        _ = c.selectTab(1, in: added[0].id)
        T.check(world.raised.count == raised + 1 && world.raised.last == 1 && world.frames == frames && c.stacks[0].tabs.map(\.windowID) == before + [3], "点图标只提到前面，不改顺序，也不改位置")

        world.windows.removeAll { $0.id != 1 }
        T.check(c.refreshObservedTabs().isEmpty && c.railShownID == nil, "只剩一扇窗口时不再准备图标条")
        let stray = CGRect(x: 480, y: 260, width: 220, height: 160)
        world.windows = []
        world.frames = [:]
        world.add(LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: stray, displayUUID: "M"))
        world.add(LiveWindow(id: 2, pid: 12, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: stray.offsetBy(dx: 24, dy: 16), displayUUID: "M"))
        T.check(stray.intersects(stray.offsetBy(dx: 24, dy: 16)) && c.refreshObservedTabs().isEmpty, "没有占住同一个格子的重叠不准备图标条")

        var clock = ZoneRailClock()
        let layoutsBefore = ud.data(forKey: WorkStore.key)
        T.check(ud.data(forKey: AppZoneStore.key) == nil && ud.data(forKey: WorkStore.key) == layoutsBefore, "图标条不写分区记录和工作模式")
        clock.pointer(hit: "M#2", at: 0)
        T.check(clock.shownID == "M#2" && ZoneRailLayout.showDelay == 0, "第一次进入就显示，不再多等一次")
        _ = clock
    }

    static func ui(_ w: NSWindow) {
        typealias T = MOTests
        T.sec("2.19.2 左侧图标条（浅色 / 深色）")
        let split = SplitController.shared
        let suite = "mo.uitest.v2192.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        let keepPrefs = split.prefs, keepDriver = split.driver, keepScreens = split.screens
        let keepLang = L.forceEnglish
        let keepDock = DockAutoHide.leftOverride
        L.forceEnglish = false
        DockAutoHide.leftOverride = false
        let world = FakeWorkWorld()
        let screen = SplitDisplay(uuid: "T192", name: "测试屏", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        split.prefs = SplitPrefs(ud)
        split.prefs.setCustom([25, 50, 25], for: "T192")
        split.prefs.setRowPercents([50, 50], column: 2, for: "T192")
        split.driver = FakeDriver()
        split.screens = FakeScreens([screen], 900)
        let zones = split.prefs.zones("T192", in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
        world.add(LiveWindow(id: 81, pid: 81, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: zones[0], displayUUID: "T192"))
        world.add(LiveWindow(id: 82, pid: 82, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: zones[0], displayUUID: "T192"))
        let work = WorkController.shared
        let restore = work.beginTest(listing: world, mover: world, defaults: ud)
        work.screensProvider = { split.screens }
        work.prefsProvider = { split.prefs }
        defer {
            restore()
            DockAutoHide.leftOverride = keepDock
            split.prefs = keepPrefs
            split.driver = keepDriver
            split.screens = keepScreens
            L.forceEnglish = keepLang
            NSApp.appearance = nil
            w.appearance = nil
            ud.removePersistentDomain(forName: suite)
            Nav.shared.sel = .monitor
        }
        _ = work.refreshObservedTabs()
        let root = w.contentView!
        Nav.shared.sel = .split
        T.settle(0.3)
        T.find(root, id: "split.row.T192")?.press()
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.25)
            T.check(T.waitUntil(3) { T.find1(root, id: "zone.rail.armed.T192#0") != nil && T.find1(root, id: "zone.tab.81") == nil }, "\(name)下左侧图标条先藏着")
        }
        let edge = ZoneRailLayout.hotEdge(in: zones[0], leftmost: true, dockAutoHidesOnLeft: false)
        work.notePointer(CGPoint(x: edge.midX, y: edge.midY), now: 0)
        let order = work.stacks.first?.tabs.map(\.windowID)
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.25)
            T.check(T.waitUntil(3) { T.find1(root, id: "zone.rail.T192#0") != nil && T.find1(root, id: "zone.tab.81") != nil && T.find1(root, id: "zone.tab.82") != nil }, "\(name)下竖排图标可以点")
        }
        let raised = world.raised.count
        T.find(root, id: "zone.tab.82")?.press()
        T.settle(0.2)
        T.check(world.raised.count == raised + 1 && world.raised.last == 82 && world.frames[81] == zones[0] && world.frames[82] == zones[0] && work.stacks.first?.tabs.map(\.windowID) == order, "点图标只提到前面，顺序不变")
        T.check(ZoneRailLayout.clearsTrafficLights(zones[0]) && ZoneRailLayout.isOnLeftNotBottom(zones[0]), "这一格的图标条不盖住红黄绿，也不在底边")
    }
}
