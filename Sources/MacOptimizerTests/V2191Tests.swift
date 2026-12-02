// 2.19.1：窗口已经在同一个分区格子里时，底部标签自己出现。
// 不要求先写「应用默认分区」，也不必点「应用到这些窗口」。不移动、不启动、不退出。
// 轻轻重叠、或只有一扇窗口占住格子，都不出标签。2.19 的 joinsStack 行为仍在。
import AppKit
import SwiftUI

enum V2191Tests {
    static func tests() {
        typealias T = MOTests
        let keep = L.forceEnglish
        L.forceEnglish = false
        let previousSink = ZoneTabOverlay.sink
        defer { L.forceEnglish = keep; ZoneTabOverlay.sink = previousSink }

        T.sec("2.19.1 说明文字中英都在")
        let zh = ZoneTabCopy.auto(en: false)
        let en = ZoneTabCopy.auto(en: true)
        T.check(!zh.isEmpty && !en.isEmpty && zh != en, "自动出现的说明有中文和英文", zh + " / " + en)
        let banned = zh + "\n" + en
        T.check(!banned.contains("Path Finder") && !banned.contains("空闲") && !banned.lowercased().contains("idle") && !banned.contains("强制退出") && !banned.lowercased().contains("force quit"), "说明不提 Path Finder、空闲 CPU 或强制退出")
        T.check(!ZoneTabWatch.shared.started, "测试过程不启动真实窗口监听")
        ZoneTabWatch.shared.schedule()
        ZoneTabWatch.shared.noteMoved()
        T.check(!ZoneTabWatch.shared.started, "没启动监听时，通知不会去读真实窗口")

        let screen = SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        let suite = "mo.v2191.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        let prefs = SplitPrefs(ud)
        prefs.setCustom([25, 50, 25], for: "M")
        T.check(prefs.setRowPercents([50, 50], column: 2, for: "M"), "右栏仍可上下拆分")
        let zones = axZones(prefs, screen)
        T.check(zones.count == 4, "1:2:1 加右栏拆分仍是四个格子")
        let tiles = ZoneTiles.current(displays: [screen], prefs: prefs, primaryHeight: 900)
        T.check(tiles.map(\.name) == ["左侧 1/4", "中间 1/2", "右侧 1/4 上方", "右侧 1/4 下方"], "格子名称仍按当前布局", tiles.map(\.name).joined(separator: "，"))
        let upper = zones[2]
        T.check(ZoneOccupancy.tile(for: upper, displayUUID: "M", in: tiles)?.name == "右侧 1/4 上方", "和格子重合的窗口落在右侧 1/4 上方")
        let short = CGRect(x: upper.minX, y: upper.minY, width: upper.width, height: upper.height * 0.70)
        let tall = CGRect(x: upper.minX, y: upper.minY, width: upper.width, height: upper.height * 0.90)
        T.check(ZoneOccupancy.tile(for: short, displayUUID: "M", in: tiles) == nil, "只盖住格子七成的窗口不算占住这个区")
        T.check(ZoneOccupancy.tile(for: tall, displayUUID: "M", in: tiles)?.index == 2, "盖住格子九成的窗口算占住这个区")
        let huge = CGRect(x: upper.minX, y: upper.minY, width: upper.width * 2, height: upper.height)
        T.check(ZoneOccupancy.tile(for: huge, displayUUID: "M", in: tiles) == nil, "比格子大出一倍的窗口不算占住这个区")

        T.sec("2.19.1 两扇窗口已经在同一个区里就出现标签")
        let world = FakeWorkWorld()
        let wechat = LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: upper, displayUUID: "M")
        let qq = LiveWindow(id: 2, pid: 12, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: upper, displayUUID: "M")
        world.add(wechat); world.add(qq)
        ud.set(Data("[]".utf8), forKey: WorkStore.key)
        let layoutsBefore = ud.data(forKey: WorkStore.key)
        let c = WorkController(listing: world, mover: world, defaults: ud)
        c.screensProvider = { FakeScreens([screen], 900) }
        c.prefsProvider = { prefs }
        var overlay: [[ZoneStack]] = []
        ZoneTabOverlay.sink = { overlay.append($0) }
        let shown = c.refreshObservedTabs()
        T.check(c.zoneStore.all().isEmpty && ud.data(forKey: AppZoneStore.key) == nil, "没有应用默认分区记录")
        T.check(ud.data(forKey: WorkStore.key) == layoutsBefore, "读窗口不会改 work.layouts.v1")
        T.check(world.moves.isEmpty && world.windows.count == 2 && world.raised.isEmpty, "为了显示标签，不移动、不启动、不把窗口提到前面")
        T.check(shown.count == 1 && shown[0].zoneName == "右侧 1/4 上方" && shown[0].tabs.map(\.windowID) == [1, 2] && shown[0].selectedID == 1, "微信和 QQ 叠在右侧 1/4 上方，标签按前后顺序", shown.map { $0.tabs.map(\.windowID) }.description)
        T.check(overlay.contains { $0.count == 1 && $0[0].tabs.count == 2 }, "桌面标签条会跟着出现")
        let moved = world.moves.count
        let note = c.selectTab(2, in: shown[0].id)
        T.check(note.contains("切换") && world.frames[1] == upper && world.frames[2] == upper && world.moves.count == moved && world.raised == [2] && world.windows.count == 2, "点标签只把那一扇提到前面", note)
        world.add(LiveWindow(id: 3, pid: 13, appKey: "com.tinyspeck.slackmacgap", appName: "Slack", title: "general", frame: upper, displayUUID: "M"))
        let again = c.refreshObservedTabs()
        T.check(again.count == 1 && again[0].tabs.map(\.windowID) == [1, 2, 3] && again[0].selectedID == 1, "新窗口加在末尾，高亮仍是最前面的那一扇，不因点过图标而改顺序")

        T.sec("2.19.1 一扇窗口或轻微重叠不出标签")
        world.windows.removeAll { $0.id == 3 }
        world.frames[2] = CGRect(x: 40, y: 50, width: 220, height: 180)
        let alone = c.refreshObservedTabs()
        T.check(alone.isEmpty && world.moves.count == moved, "一个区里只剩一扇窗口时标签消失，窗口也不动")
        let left = zones[0]
        let mid = zones[1]
        let nudge: CGFloat = 18
        let nudgedLeft = left.offsetBy(dx: nudge, dy: 0)
        let nudgedMid = mid.offsetBy(dx: -nudge, dy: 0)
        T.check(nudgedLeft.intersects(nudgedMid), "这两个窗口彼此有一点重叠")
        T.check(ZoneOccupancy.tile(for: nudgedLeft, displayUUID: "M", in: tiles)?.index == 0 && ZoneOccupancy.tile(for: nudgedMid, displayUUID: "M", in: tiles)?.index == 1, "轻微越界仍各自留在原来的格子")
        world.frames[1] = nudgedLeft
        world.frames[2] = nudgedMid
        T.check(c.refreshObservedTabs().isEmpty, "分属两个格子的轻微重叠不出现标签")
        let stray = CGRect(x: 480, y: 260, width: 260, height: 180)
        let stray2 = stray.offsetBy(dx: 36, dy: 24)
        T.check(stray.intersects(stray2), "两扇无关窗口也可以互相压住一角")
        T.check(ZoneOccupancy.tile(for: stray, displayUUID: "M", in: tiles) == nil && ZoneOccupancy.tile(for: stray2, displayUUID: "M", in: tiles) == nil, "没有占住任何一个格子")
        world.frames[1] = stray
        world.frames[2] = stray2
        T.check(c.refreshObservedTabs().isEmpty && world.windows.count == 2, "不是同一个区的重叠不出现标签，也不增删窗口")

        T.sec("2.19.1 自定义比例按那一块屏幕的格子")
        let customDefaults = UserDefaults(suiteName: suite + ".custom")!
        customDefaults.removePersistentDomain(forName: suite + ".custom")
        let customPrefs = SplitPrefs(customDefaults)
        customPrefs.setCustom([40, 60], for: "M")
        let customZones = axZones(customPrefs, screen)
        let customTiles = ZoneTiles.current(displays: [screen], prefs: customPrefs, primaryHeight: 900)
        T.check(customZones.count == 2 && customTiles.map(\.name) == ["左侧 40%", "右侧 60%"], "自定义 40/60 的格子名称", customTiles.map(\.name).joined(separator: "，"))
        world.frames[1] = customZones[0]
        world.frames[2] = customZones[0]
        c.prefsProvider = { customPrefs }
        let customStacks = c.refreshObservedTabs()
        T.check(customStacks.count == 1 && customStacks[0].zoneName == "左侧 40%" && customStacks[0].tabs.count == 2, "自定义格子里的两扇窗口也会出标签")
        world.frames[2] = customZones[1]
        T.check(c.refreshObservedTabs().isEmpty, "自定义布局里各占一个格子时没有标签")
        c.prefsProvider = { prefs }
        let bare = SplitPrefs(UserDefaults(suiteName: suite + ".bare")!)
        c.prefsProvider = { bare }
        world.frames[1] = upper
        world.frames[2] = upper
        T.check(ZoneTiles.current(displays: [screen], prefs: bare, primaryHeight: 900).isEmpty && c.refreshObservedTabs().isEmpty, "这块屏幕没有分区布局时，即使两扇窗口重合也不出标签")
        c.prefsProvider = { prefs }

        T.sec("2.19.1 只认窗口中心所在的那块屏幕")
        let other = SplitDisplay(uuid: "S", name: "外接显示器", visible: CGRect(x: 1440, y: 0, width: 1440, height: 875), scale: 2)
        let foreign = ZoneTile(displayUUID: "S", index: 2, name: "右侧 1/4 上方", rect: upper.offsetBy(dx: 1440, dy: 0))
        let mixed = tiles + [foreign]
        let pair = [
            LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: upper, displayUUID: "M"),
            LiveWindow(id: 2, pid: 12, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: upper, displayUUID: "S"),
        ]
        let onM = ZoneOccupancy.stacks(windows: pair, displays: [screen, other], tiles: mixed, primaryHeight: 900)
        T.check(onM.count == 1 && onM[0].displayUUID == "M" && onM[0].tabs.count == 2, "两扇窗口的矩形在内建屏的格子上，就按内建屏算，不因为记录里的屏幕编号拆开")
        let onS = LiveWindow(id: 8, pid: 18, appKey: "com.apple.Notes", appName: "备忘录", title: "购物", frame: foreign.rect, displayUUID: "S")
        let separated = ZoneOccupancy.stacks(windows: [pair[0], onS], displays: [screen, other], tiles: mixed, primaryHeight: 900)
        T.check(separated.isEmpty, "两块屏幕上各一扇窗口，即使格子序号相同也不合成一条标签")

        T.sec("2.19.1 工作模式恢复后，已经叠在同一区的窗口出标签")
        world.windows = []
        world.frames = [:]
        world.moves = []
        world.raised = []
        world.add(LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: upper, displayUUID: "M"))
        world.add(LiveWindow(id: 2, pid: 12, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: upper, displayUUID: "M"))
        let captured = WorkPlanner.capture(name: "聊天", selected: [1, 2], live: world.liveWindows(), displays: [screen], primaryHeight: 900, now: Date(timeIntervalSince1970: 1_700_000_000), id: UUID(uuidString: "BBBBBBBB-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!)
        guard case .success(var layout) = captured else { T.check(false, "能保存已经叠好的窗口"); return }
        layout.windows.append(WorkSlot(appKey: "com.apple.Safari", appName: "Safari", title: "开始", displayUUID: "M", displayName: screen.name, relX: 12, relY: 12, width: 200, height: 160))
        T.check(c.store.write([layout]), "工作模式仍写在 work.layouts.v1")
        let parked = CGRect(x: 30, y: 40, width: 200, height: 160)
        world.frames[1] = parked
        world.frames[2] = parked.offsetBy(dx: 20, dy: 16)
        T.check(c.refreshObservedTabs().isEmpty, "挪开之后标签先消失")
        T.check(c.confirmRestore().contains("先预览") && world.moves.isEmpty, "恢复仍要先预览")
        _ = c.stageRestore(layout.id)
        let beforeRestore = world.windows.count
        _ = c.confirmRestore()
        T.check(world.frames[1] == upper && world.frames[2] == upper && world.windows.count == beforeRestore && !world.windows.contains { $0.appKey == "com.apple.Safari" }, "恢复把两扇窗口放回同一个区，没有启动 Safari")
        T.check(c.stacks.count == 1 && c.stacks[0].tabs.map(\.windowID) == [1, 2], "恢复之后底部标签出现")
        let countAfter = world.windows.count
        _ = c.undoMove()
        T.check(world.frames[1] == parked && c.stacks.isEmpty && world.windows.count == countAfter, "撤销恢复后窗口回去，标签收起，应用数量不变")

        T.sec("2.19.1 预览不抬标签；确认叠放和旧的一区一窗都还在")
        world.frames[1] = CGRect(x: 12, y: 18, width: 180, height: 140)
        world.frames[2] = CGRect(x: 24, y: 28, width: 180, height: 140)
        world.moves = []
        world.raised = []
        T.check(c.zoneStore.write([]), "先清掉分区记录")
        overlay = []
        _ = c.assign(appKey: wechat.appKey, name: "微信", display: screen, column: 2, half: .top)
        _ = c.assign(appKey: qq.appKey, name: "QQ", display: screen, column: 2, half: .top)
        T.check(c.zoneStore.all().count == 2 && c.zoneStore.all().allSatisfy(\.joinsStack) && world.moves.isEmpty, "后放进同一区的指定仍会叠放，指定本身不移动")
        _ = c.stageZones(displayUUID: "M")
        T.check(overlay.isEmpty && world.moves.isEmpty, "预览不把桌面标签条抬起来，也不移动窗口")
        _ = c.confirmZones()
        T.check(world.frames[1] == upper && world.frames[2] == upper && world.raised == [1] && world.windows.count == 2, "确认后两扇窗口进入同一个格子，并仍把第一扇提到前面")
        T.check(c.stacks.count == 1 && Set(c.stacks[0].tabs.map(\.windowID)) == [1, 2], "确认之后标签对应这两扇窗口")
        T.check(overlay.contains { $0.contains { $0.tabs.count >= 2 } }, "确认会把桌面标签条放出来")
        _ = c.undoMove()
        world.moves = []
        world.raised = []
        T.check(c.zoneStore.write([
            AppZone(appKey: wechat.appKey, appName: "微信", displayUUID: "M", displayName: screen.name, column: 2, half: .top),
            AppZone(appKey: qq.appKey, appName: "QQ", displayUUID: "M", displayName: screen.name, column: 2, half: .top),
        ]), "写回没有 joinsStack 的旧指定")
        T.check(c.zoneStore.all().allSatisfy { $0.joinsStack == false }, "缺省仍是不叠放")
        let plain = AppZonePlanner.plan(assignments: c.zoneStore.all(), display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        T.check(plain.filter(\.isMove).count == 1 && plain.contains { if case .skip(.zoneTaken(_, _, _)) = $0.action { return true }; return false }, "旧记录仍是一区一窗，后来的应用跳过")
        overlay = []
        _ = c.stageZones(displayUUID: "M")
        _ = c.confirmZones()
        let onZone = [world.frames[1], world.frames[2]].filter { $0 == upper }.count
        T.check(onZone == 1 && c.stacks.isEmpty && world.windows.count == 2, "不叠放的确认只会放进一扇窗口，因此没有标签")
        customDefaults.removePersistentDomain(forName: suite + ".custom")
    }

    static func ui(_ w: NSWindow) {
        typealias T = MOTests
        T.sec("2.19.1 自动标签（浅色 / 深色）")
        let split = SplitController.shared
        let suite = "mo.uitest.v2191.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        let keepPrefs = split.prefs, keepDriver = split.driver, keepScreens = split.screens
        let keepLang = L.forceEnglish
        let previousSink = ZoneTabOverlay.sink
        L.forceEnglish = false
        let world = FakeWorkWorld()
        let screen = SplitDisplay(uuid: "T191", name: "测试屏", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        split.prefs = SplitPrefs(ud)
        split.prefs.setCustom([25, 50, 25], for: "T191")
        split.prefs.setRowPercents([50, 50], column: 2, for: "T191")
        split.driver = FakeDriver()
        split.screens = FakeScreens([screen], 900)
        let zones = split.prefs.zones("T191", in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
        let upper = zones[2]
        let left = zones[0]
        world.add(LiveWindow(id: 71, pid: 71, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: upper, displayUUID: "T191"))
        world.add(LiveWindow(id: 72, pid: 72, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: upper, displayUUID: "T191"))
        world.add(LiveWindow(id: 73, pid: 73, appKey: "com.google.Chrome", appName: "Chrome", title: "Docs", frame: left, displayUUID: "T191"))
        let work = WorkController.shared
        let restore = work.beginTest(listing: world, mover: world, defaults: ud)
        work.screensProvider = { split.screens }
        work.prefsProvider = { split.prefs }
        var overlay: [[ZoneStack]] = []
        ZoneTabOverlay.sink = { overlay.append($0) }
        defer {
            restore()
            ZoneTabOverlay.sink = previousSink
            split.prefs = keepPrefs
            split.driver = keepDriver
            split.screens = keepScreens
            L.forceEnglish = keepLang
            NSApp.appearance = nil
            w.appearance = nil
            ud.removePersistentDomain(forName: suite)
            Nav.shared.sel = .monitor
        }
        let root = w.contentView!
        let keepDock = DockAutoHide.leftOverride
        DockAutoHide.leftOverride = false
        defer { DockAutoHide.leftOverride = keepDock }
        _ = work.refreshObservedTabs()
        T.check(work.zoneStore.all().isEmpty && world.moves.isEmpty && world.windows.count == 3 && work.railShownID == nil, "还没指定默认分区，图标条也还藏着")
        T.check(overlay.contains { $0.contains { $0.tabs.map(\.windowID).sorted() == [71, 72] } }, "浮层收到右侧区的两个图标，但默认不滑出")
        Nav.shared.sel = .split
        T.settle(0.3)
        T.find(root, id: "split.row.T191")?.press()
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.25)
            let hidden = T.waitUntil(3) { T.find1(root, id: "zone.rail.armed.T191#2") != nil && T.find1(root, id: "zone.tab.71") == nil && T.find1(root, id: "zone.tab.73") == nil }
            T.check(hidden, "\(name)下图标条已准备好，但指针没到左缘时不出现", Self.zoneAX(root))
        }
        let edge = ZoneRailLayout.hotEdge(in: upper, leftmost: false, dockAutoHidesOnLeft: false)
        let hot = CGPoint(x: edge.midX, y: edge.midY)
        work.notePointer(hot, now: 0)
        T.check(work.railShownID == nil, "刚碰到左缘、延迟还没到时仍然藏着")
        work.notePointer(hot, now: ZoneRailLayout.showDelay)
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.25)
            let shown = T.waitUntil(3) { T.find1(root, id: "zone.rail.T191#2") != nil && T.find1(root, id: "zone.tab.71") != nil && T.find1(root, id: "zone.tab.72") != nil && T.find1(root, id: "zone.tab.73") == nil }
            T.check(shown, "\(name)下竖排图标出现在左侧，单独一扇没有", Self.zoneAX(root))
        }
        let orderBefore = work.stacks.first?.tabs.map(\.windowID)
        let raisedBefore = world.raised.count
        let frames = (world.frames[71], world.frames[72], world.frames[73])
        T.find(root, id: "zone.tab.72")?.press()
        T.settle(0.3)
        T.check(world.frames[71] == frames.0 && world.frames[72] == frames.1 && world.frames[73] == frames.2 && world.raised.count == raisedBefore + 1 && world.raised.last == 72 && world.windows.count == 3, "点图标只把那一扇提到前面")
        T.check(work.stacks.first?.tabs.map(\.windowID) == orderBefore, "点图标不改变顺序")
        let away = CGPoint(x: upper.midX, y: upper.midY)
        work.notePointer(away, now: 30)
        T.check(work.railShownID != nil, "刚离开左缘时图标条还在")
        work.notePointer(away, now: 30 + ZoneRailLayout.hideDelay)
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.2)
            T.check(T.waitUntil(2) { T.find1(root, id: "zone.tab.71") == nil && T.find1(root, id: "zone.rail.armed.T191#2") != nil }, "\(name)下离开左缘稍等后图标条藏回去")
        }

        world.frames[72] = CGRect(x: 48, y: 64, width: 200, height: 160)
        _ = work.refreshObservedTabs()
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.2)
            T.check(T.waitUntil(2) { T.find1(root, id: "zone.tab.71") == nil && T.find1(root, id: "zone.tab.72") == nil }, "\(name)下一扇窗口占住格子时没有标签")
        }
        let stray = CGRect(x: 460, y: 240, width: 280, height: 200)
        world.frames[71] = stray
        world.frames[72] = stray.offsetBy(dx: 32, dy: 18)
        _ = work.refreshObservedTabs()
        T.check(stray.intersects(world.frames[72]!) && world.frames[73] == left, "两扇窗口互相压住一角，Chrome 仍单独在左区")
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.2)
            T.check(T.waitUntil(2) { T.find1(root, id: "zone.tab.71") == nil && T.find1(root, id: "zone.tab.72") == nil && T.find1(root, id: "zone.tab.73") == nil }, "\(name)下不是同一个区的重叠没有标签")
        }

        NSApp.appearance = NSAppearance(named: .aqua)
        w.appearance = NSAppearance(named: .aqua)
        world.frames[71] = CGRect(x: 20, y: 30, width: 200, height: 160)
        world.frames[72] = CGRect(x: 36, y: 48, width: 200, height: 160)
        world.moves = []
        _ = work.refreshObservedTabs()
        T.find(root, id: "zone.row.com.tencent.xinWeChat")?.press()
        T.settle(0.2)
        T.find(root, id: "zone.pick.2")?.press()
        T.find(root, id: "zone.row.com.tencent.qq")?.press()
        T.settle(0.2)
        T.find(root, id: "zone.pick.2")?.press()
        let staged = world.moves.count
        overlay = []
        T.find(root, id: "zone.apply")?.press()
        let previewShown = T.waitUntil(3) { T.find1(root, id: "zone.step.0") != nil }
        T.check(previewShown && world.moves.count == staged && !overlay.contains { $0.contains { $0.tabs.count >= 2 } }, "叠放预览出现时还没移动，也还没把桌面标签抬起来")
        T.find(root, id: "zone.confirm")?.press()
        T.settle(0.3)
        T.check(world.frames[71] == upper && world.frames[72] == upper && world.frames[73] == left && world.windows.count == 3, "确认后微信和 QQ 进入右侧上方，Chrome 留在左区")
        T.check(work.zoneStore.all().filter { $0.displayUUID == "T191" }.allSatisfy(\.joinsStack), "再放进已有窗口的区时仍会叠放")
        T.check(work.railShownID == nil, "确认之后图标条先藏着")
        let confirmed = ZoneRailLayout.hotEdge(in: upper, leftmost: false, dockAutoHidesOnLeft: false)
        work.notePointer(CGPoint(x: confirmed.midX, y: confirmed.midY), now: 20)
        work.notePointer(CGPoint(x: confirmed.midX, y: confirmed.midY), now: 20 + ZoneRailLayout.showDelay)
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.2)
            T.check(T.waitUntil(2) { T.find1(root, id: "zone.tab.71") != nil && T.find1(root, id: "zone.tab.72") != nil }, "\(name)下确认叠放后，移到左缘仍能滑出图标")
        }
    }

    private static func axZones(_ prefs: SplitPrefs, _ screen: SplitDisplay) -> [CGRect] {
        prefs.zones(screen.uuid, in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
    }

    private static func zoneAX(_ root: NSObject) -> String {
        var ids: [String] = []
        var stack: [NSObject] = [root]
        var n = 0
        while let node = stack.popLast(), n < 20000, ids.count < 40 {
            n += 1
            let id = MOTests.axString(node, "accessibilityIdentifier")
            if id.hasPrefix("zone.tab") { ids.append(id) }
            stack.append(contentsOf: MOTests.axChildren(node))
        }
        return ids.isEmpty ? "无 zone.tab" : ids.joined(separator: ",")
    }
}
