// 2.19：多窗口角色、同一区叠放三扇及以上并靠底部标签切换、侧栏收藏与排序。
// 逻辑用假窗口。不启动应用，不退出应用。工作模式键和应用默认分区键保持不变。
import AppKit
import SwiftUI

enum V219Tests {
    static func tests() {
        typealias T = MOTests
        let keep = L.forceEnglish
        L.forceEnglish = false
        defer { L.forceEnglish = keep }

        T.sec("2.19 旧的分区记录仍然是最前面的窗口，并且不叠放")
        let old = Data(#"[{"appKey":"com.google.Chrome","appName":"Chrome","displayUUID":"M","displayName":"内建","column":1,"half":"whole"}]"#.utf8)
        let decoded = (try? JSONDecoder().decode([AppZone].self, from: old)) ?? []
        T.check(decoded.count == 1 && decoded[0].role == .front && decoded[0].joinsStack == false && decoded[0].id == "com.google.Chrome@M", "2.18 的分区 JSON 读出来仍是最前面的窗口、不叠放")
        let suite = "mo.v219.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        ud.set(old, forKey: AppZoneStore.key)
        T.check(AppZoneStore(ud).all() == decoded, "split.appZones.v1 仍能读旧记录")
        T.check(ud.data(forKey: WorkStore.key) == nil, "读分区不会写工作模式")
        ud.set(Data("[]".utf8), forKey: WorkStore.key)
        _ = AppZoneStore(ud).write(decoded)
        T.check(ud.data(forKey: WorkStore.key) == Data("[]".utf8), "写分区不会改 work.layouts.v1")

        T.sec("2.19 带鱼屏默认仍是 1:2:1")
        T.check(SplitTemplate.threeCol.weights == [1, 2, 1] && SplitCustom.seed(from: [1, 2, 1]) == [25, 50, 25], "超宽默认仍是 1:2:1，换算成 25/50/25")

        let screen = SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        let prefs = SplitPrefs(ud)
        prefs.setCustom([25, 50, 25], for: "M")
        T.check(prefs.setRowPercents([50, 50], column: 2, for: "M"), "右栏仍可上下拆分")
        let zones = prefs.zones("M", in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
        T.check(zones.count == 4, "三栏加右栏拆分仍是四个矩形")

        let world = FakeWorkWorld()
        let wechat = LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: CGRect(x: 10, y: 10, width: 200, height: 200), displayUUID: "M")
        let telegram = LiveWindow(id: 2, pid: 12, appKey: "ru.keepcoder.Telegram", appName: "Telegram", title: "Work", frame: CGRect(x: 20, y: 20, width: 200, height: 200), displayUUID: "M")
        let qq = LiveWindow(id: 3, pid: 13, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: CGRect(x: 30, y: 30, width: 200, height: 200), displayUUID: "M")
        let slack = LiveWindow(id: 4, pid: 14, appKey: "com.tinyspeck.slackmacgap", appName: "Slack", title: "general", frame: CGRect(x: 40, y: 40, width: 200, height: 200), displayUUID: "M")
        world.add(wechat); world.add(telegram); world.add(qq); world.add(slack)
        func zone(_ window: LiveWindow, stack: Bool) -> AppZone {
            AppZone(appKey: window.appKey, appName: window.appName, displayUUID: "M", displayName: "内建显示器", column: 2, half: .top, joinsStack: stack)
        }
        let plain = AppZonePlanner.plan(assignments: [zone(wechat, stack: false), zone(telegram, stack: false), zone(qq, stack: false)], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        T.check(plain.filter(\.isMove).count == 1 && plain.dropFirst().allSatisfy { if case .skip(.zoneTaken(_, _, _)) = $0.action { return true }; return false }, "没有要求叠放时，仍是一区一窗")
        let beforeIDs = world.liveWindows().map(\.id)
        let stacked = AppZonePlanner.plan(assignments: [zone(wechat, stack: true), zone(telegram, stack: true), zone(qq, stack: true)], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        let rects = stacked.compactMap { step -> CGRect? in if case .move(_, let rect, _, _) = step.action { return rect }; return nil }
        T.check(stacked.filter(\.isMove).count == 3 && Set(rects.map { NSStringFromRect($0) }).count == 1 && rects.first == zones[2], "三个窗口叠进右上区，矩形就是原来的区")
        T.check(world.liveWindows().map(\.id) == beforeIDs && world.moves.isEmpty, "计划本身不移动窗口，也不多出窗口")
        let bars = ZoneStackBuilder.stacks(from: stacked, live: world.liveWindows())
        T.check(bars.count == 1 && bars[0].tabs.map(\.windowID) == [1, 2, 3] && bars[0].selectedID == 1, "底部标签按叠放顺序排列，默认最前面的一扇")
        T.check(ZoneTabLayout.staysInside(zones[2]), "标签条落在区的底边内侧")
        T.check(ZoneTabSwitch.windowToRaise(2, in: bars[0]) == 2 && ZoneTabSwitch.windowToRaise(99, in: bars[0]) == nil, "只能切换已经叠在这个区里的窗口")
        let four = AppZonePlanner.plan(assignments: [zone(wechat, stack: true), zone(telegram, stack: true), zone(qq, stack: true), zone(slack, stack: true)], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        T.check(four.filter(\.isMove).count == 4, "四个窗口也可以叠在同一个区，不设三扇上限")

        T.sec("2.19 同一应用的多扇窗口可以分别指定")
        let docs = LiveWindow(id: 31, pid: 21, appKey: "com.google.Chrome", appName: "Chrome", title: "Docs", frame: CGRect(x: 1, y: 1, width: 100, height: 100), displayUUID: "M")
        let mail = LiveWindow(id: 32, pid: 21, appKey: "com.google.Chrome", appName: "Chrome", title: "Mail", frame: CGRect(x: 2, y: 2, width: 100, height: 100), displayUUID: "M")
        let third = LiveWindow(id: 33, pid: 21, appKey: "com.google.Chrome", appName: "Chrome", title: "Calendar", frame: CGRect(x: 3, y: 3, width: 100, height: 100), displayUUID: "M")
        world.windows = []; world.frames = [:]; world.add(docs); world.add(mail); world.add(third)
        let front = AppZone(appKey: docs.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 1, half: .whole, role: .front)
        let titled = AppZone(appKey: docs.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 0, half: .whole, role: .title("Mail"))
        let missing = AppZone(appKey: docs.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 2, half: .top, role: .ordinal(5))
        let roles = AppZonePlanner.plan(assignments: [front, titled, missing], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        func moved(_ key: UInt32, _ steps: [AppZonePlanner.Step]) -> CGRect? {
            for step in steps { if case .move(let id, let rect, _, _) = step.action, id == key { return rect } }
            return nil
        }
        let listed = ZoneWindowRoles.extras([docs, mail, third], appKey: docs.appKey)
        T.check(listed.map(\.id) == [32, 33] && listed[0].role == .title("Mail") && listed[1].role == .title("Calendar"), "第二扇及以后的窗口按标题单独列出")
        T.check(moved(31, roles) == zones[1] && moved(32, roles) == zones[0], "最前面的窗口和标题为 Mail 的窗口去不同的区")
        T.check(roles.contains { if case .skip(.roleMissing(_, _)) = $0.action { return true }; return false }, "对不上的窗口角色会跳过")
        T.check(world.windows.count == 3, "跳过角色不会新建窗口")
        let same = [
            AppZone(appKey: docs.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 1, half: .whole, role: .title("Docs"), joinsStack: true),
            AppZone(appKey: docs.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 1, half: .whole, role: .title("Mail"), joinsStack: true),
            AppZone(appKey: docs.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 1, half: .whole, role: .title("Calendar"), joinsStack: true),
        ]
        let pile = AppZonePlanner.plan(assignments: same, display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        let pileRects = pile.compactMap { step -> CGRect? in if case .move(_, let rect, _, _) = step.action { return rect }; return nil }
        T.check(pile.filter(\.isMove).count == 3 && Set(pileRects.map { NSStringFromRect($0) }).count == 1, "同一应用的三扇窗口可以叠进同一个区")
        if case .move(_, _, _, let extra) = pile.first?.action { T.check(extra == 0, "三扇都指定了，就没有「另外的窗口保持不动」") } else { T.check(false, "叠放步骤存在") }
        let absent = AppZone(appKey: "com.apple.Safari", appName: "Safari", displayUUID: "M", displayName: "内建显示器", column: 0, half: .whole, joinsStack: true)
        let skipped = AppZonePlanner.plan(assignments: [absent], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.appNotRunning(_))? = skipped.first?.action {
            T.check(skipped[0].action == .skip(.appNotRunning(app: "Safari")) && world.windows.count == 3, "没打开的应用仍然跳过，不会为了叠放去启动")
        } else { T.check(false, "未运行的应用应跳过") }

        T.sec("2.19 底部标签只把选中的窗口提到前面")
        let c = WorkController(listing: world, mover: world, defaults: ud)
        c.screensProvider = { FakeScreens([screen], 900) }
        c.prefsProvider = { prefs }
        // 上面用同一套设置写过一条旧的「最前面窗口」记录。这里先清掉，否则它也会被算进叠放。
        T.check(c.zoneStore.write([]), "开始叠放前清掉前面留下的分区记录")
        _ = c.assign(appKey: docs.appKey, name: "Chrome", display: screen, column: 1, half: .whole, role: .title("Docs"))
        _ = c.assign(appKey: docs.appKey, name: "Chrome", display: screen, column: 1, half: .whole, role: .title("Mail"))
        _ = c.assign(appKey: docs.appKey, name: "Chrome", display: screen, column: 1, half: .whole, role: .title("Calendar"))
        let stackedZones = c.zoneStore.all()
        T.check(stackedZones.count == 3 && stackedZones.allSatisfy(\.joinsStack), "再放进已有窗口的区时，这几条指定都会叠放")
        T.check(c.confirmZones().contains("先预览") && world.moves.isEmpty, "叠放也要先预览")
        _ = c.stageZones(displayUUID: "M")
        let framesBefore = world.frames
        _ = c.confirmZones()
        T.check(world.frames[31] == zones[1] && world.frames[32] == zones[1] && world.frames[33] == zones[1], "确认后三扇窗口的矩形相同")
        T.check(world.raised == [31], "应用后把叠放的第一扇提到前面")
        let movedOnce = world.moves.count
        let stackID = c.stacks.first?.id ?? ""
        let note = c.selectTab(32, in: stackID)
        T.check(note.contains("切换") && world.frames == [31: zones[1], 32: zones[1], 33: zones[1]] && world.moves.count == movedOnce && world.raised.last == 32, "切换标签不改变位置，只把那一扇提到前面", note)
        T.check(world.windows.count == 3, "切换标签不启动、不退出")
        _ = c.undoMove()
        T.check(world.frames[31] == framesBefore[31] && world.frames[32] == framesBefore[32] && c.stacks.isEmpty, "撤销会把窗口放回，并收起标签")

        T.sec("2.19 侧栏收藏和排序")
        let empty = SidebarLayout()
        T.check(SidebarCatalog.sections(empty).map(\.title) == navGroups, "没有收藏时侧栏分组与原来一致")
        T.check(SidebarCatalog.shortcutPages(empty).map(\.id) == navPages.filter { $0.group != "设置" }.map(\.id), "没有收藏时 ⌘1–9 仍按原来的顺序")
        var layout = SidebarCatalog.toggleFavorite("tool.resources", layout: empty)
        layout = SidebarCatalog.toggleFavorite("settings", layout: layout)
        T.check(layout.favorites == ["tool.resources"], "可以收藏资源排行，不能收藏设置")
        T.check(SidebarCatalog.sections(layout).first?.title == "收藏" && SidebarCatalog.sections(layout).first?.pages.map(\.id) == [.tool(.resources)], "收藏出现在侧栏顶部")
        T.check(SidebarCatalog.shortcutPages(layout).first?.id == .tool(.resources), "⌘1 跟着看到的收藏")
        T.check(SidebarCatalog.pages(in: "全部工具", layout: layout).contains { $0.id == .tool(.resources) }, "收藏的工具仍留在原来的组里")
        let tools = SidebarCatalog.pages(in: "全部工具", layout: empty).map(\.id.storageKey)
        var ordered = SidebarCatalog.move(tools[0], by: 1, layout: empty)
        T.check(SidebarCatalog.pages(in: "全部工具", layout: ordered).map(\.id.storageKey) == [tools[1], tools[0]] + Array(tools.dropFirst(2)), "同一组里可以交换相邻两项")
        let statusBefore = SidebarCatalog.pages(in: "状态", layout: ordered).map(\.id)
        ordered = SidebarCatalog.move("overview", by: -1, layout: ordered)
        T.check(SidebarCatalog.pages(in: "状态", layout: ordered).map(\.id) == statusBefore, "已经在组顶时上移不会跨到别的组")
        layout = SidebarCatalog.moveFavorite("tool.resources", by: 1, layout: SidebarCatalog.toggleFavorite("tool.browsers", layout: layout))
        T.check(layout.favorites == ["tool.browsers", "tool.resources"], "收藏之间可以排序")
        ud.set(Data("nope".utf8), forKey: SidebarCatalog.key)
        T.check(SidebarCatalog.load(ud) == SidebarLayout(), "读不到的侧栏设置按默认，不崩溃")
        let junk = try! JSONEncoder().encode(SidebarLayout(favorites: ["nope", "tool.spotlight", "tool.spotlight"], order: ["tool.vpn", "missing"]))
        ud.set(junk, forKey: SidebarCatalog.key)
        let cleaned = SidebarCatalog.load(ud)
        T.check(cleaned.favorites == ["tool.spotlight"] && !cleaned.order.contains("missing") && cleaned.order.contains("overview"), "不认识的页面被丢掉，缺的页面按原顺序补上")
        ud.removePersistentDomain(forName: suite)
    }

    /// 点开应用后辅助功能树里实际有哪些分区标识。真机上控件没出现时用来看是没展开，还是标识不一样。
    static func zoneAX(_ root: NSObject) -> String {
        var ids: [String] = []
        var stack: [NSObject] = [root]
        var n = 0
        while let x = stack.popLast(), n < 20000, ids.count < 60 {
            n += 1
            let id = MOTests.axString(x, "accessibilityIdentifier")
            if id.hasPrefix("zone.") || id.hasPrefix("work.win.") { ids.append(id) }
            stack.append(contentsOf: MOTests.axChildren(x))
        }
        return ids.isEmpty ? "无 zone/work.win 标识" : ids.joined(separator: ",")
    }

    static func ui(_ w: NSWindow) {
        typealias T = MOTests
        T.sec("2.19 叠放标签与侧栏收藏（浅色 / 深色）")
        let split = SplitController.shared
        let suite = "mo.uitest.v219.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        let keepPrefs = split.prefs, keepDriver = split.driver, keepScreens = split.screens
        let keepLang = L.forceEnglish
        L.forceEnglish = false
        let world = FakeWorkWorld()
        let screen = SplitDisplay(uuid: "T219", name: "测试屏", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        world.add(LiveWindow(id: 41, pid: 41, appKey: "com.google.Chrome", appName: "Chrome", title: "Docs", frame: CGRect(x: 8, y: 8, width: 300, height: 300), displayUUID: "T219"))
        world.add(LiveWindow(id: 42, pid: 42, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: CGRect(x: 20, y: 20, width: 280, height: 280), displayUUID: "T219"))
        world.add(LiveWindow(id: 43, pid: 43, appKey: "ru.keepcoder.Telegram", appName: "Telegram", title: "Work", frame: CGRect(x: 30, y: 30, width: 260, height: 260), displayUUID: "T219"))
        world.add(LiveWindow(id: 44, pid: 44, appKey: "com.google.Chrome", appName: "Chrome", title: "Mail", frame: CGRect(x: 40, y: 40, width: 240, height: 240), displayUUID: "T219"))
        split.prefs = SplitPrefs(ud)
        split.prefs.setCustom([25, 50, 25], for: "T219")
        split.driver = FakeDriver()
        split.screens = FakeScreens([screen], 900)
        let work = WorkController.shared
        let restore = work.beginTest(listing: world, mover: world, defaults: ud)
        work.screensProvider = { split.screens }
        work.prefsProvider = { split.prefs }
        let restoreSidebar = SidebarStore.shared.beginTest(defaults: ud)
        defer {
            restore()
            restoreSidebar()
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
        Nav.shared.sel = .split
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.3)
            T.check(T.waitUntil(3) { T.find1(root, id: "zone.section") != nil && T.find1(root, id: "zone.row.com.google.Chrome") != nil }, "\(name)下分区页可以指定应用")
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        w.appearance = NSAppearance(named: .aqua)
        work.refresh()
        let windowList = work.windows.map { "\($0.id):\($0.appKey)" }.joined(separator: ",")
        T.check(ZoneWindowRoles.extras(work.windows, appKey: "com.google.Chrome").contains { $0.id == 44 }, "分区页的窗口列表里有 Chrome 的第二扇", windowList)
        T.find(root, id: "split.row.T219")?.press()
        T.check(T.waitUntil(3) { T.find1(root, id: "zone.nolayout") == nil && T.find1(root, id: "split.row.T219") != nil }, "测试屏有分区布局，不再显示「还没选分区」", Self.zoneAX(root))
        T.find(root, id: "zone.row.com.google.Chrome")?.press()
        let shown = T.waitUntil(3) { T.find1(root, id: "zone.win.44") != nil && T.find1(root, id: "zone.win.44.pick.0") != nil }
        T.check(shown, "同一个应用的第二扇窗口可以单独指定", windowList + " | " + Self.zoneAX(root))
        T.find(root, id: "zone.pick.0")?.press()
        T.find(root, id: "zone.win.44.pick.0")?.press()
        T.find(root, id: "zone.row.com.tencent.xinWeChat")?.press()
        T.find(root, id: "zone.pick.0")?.press()
        let moves = world.moves.count
        T.find(root, id: "zone.apply")?.press()
        let previewShown = T.waitUntil(3) { T.find1(root, id: "zone.step.0") != nil }
        T.check(previewShown && world.moves.count == moves, "叠放预览出现时还没有移动")
        T.find(root, id: "zone.confirm")?.press()
        T.settle(0.3)
        let placed = split.prefs.zones("T219", in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
        T.check(world.frames[41] == placed[0] && world.frames[44] == placed[0] && world.frames[42] == placed[0], "三扇窗口叠进左侧区")
        T.check(world.frames[43] == CGRect(x: 30, y: 30, width: 260, height: 260), "没有指定的 Telegram 留在原地")
        let keepDock = DockAutoHide.leftOverride
        DockAutoHide.leftOverride = false
        defer { DockAutoHide.leftOverride = keepDock }
        let edge = ZoneRailLayout.hotEdge(in: placed[0], leftmost: true, dockAutoHidesOnLeft: false)
        work.notePointer(CGPoint(x: edge.midX, y: edge.midY), now: 0)
        work.notePointer(CGPoint(x: edge.midX, y: edge.midY), now: ZoneRailLayout.showDelay)
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.25)
            T.check(T.waitUntil(2) { T.find1(root, id: "zone.tab.41") != nil && T.find1(root, id: "zone.tab.44") != nil && T.find1(root, id: "zone.tab.42") != nil }, "\(name)下移到左缘后，竖排图标列出叠放的窗口")
        }
        let raisedBefore = world.raised.count
        T.find(root, id: "zone.tab.44")?.press()
        T.settle(0.3)
        T.check(world.frames[41] == placed[0] && world.frames[44] == placed[0] && world.raised.count == raisedBefore + 1 && world.raised.last == 44, "点标签只切换前后，不改矩形")

        Nav.shared.sel = .settings
        T.settle(0.4)
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.25)
            T.check(T.waitUntil(2) { T.find1(root, id: "sidebar.editor") != nil && T.find1(root, id: "sidebar.fav.tool.resources") != nil }, "\(name)下设置页可以收藏工具")
        }
        T.find(root, id: "sidebar.fav.tool.resources")?.press()
        T.settle(0.3)
        T.check(T.find1(root, id: "sidebar.favorites") != nil && T.find1(root, id: "sidebar.pin.tool.resources") != nil, "收藏后侧栏顶部出现这一项")
        T.find(root, id: "sidebar.down.tool.resources")?.press()
        T.settle(0.2)
        let tools = SidebarCatalog.pages(in: "全部工具", layout: SidebarStore.shared.layout).map(\.id.storageKey)
        T.check(tools.first == "tool.browsers" && tools.dropFirst().first == "tool.resources", "资源排行可以在全部工具里下移一位", tools.joined(separator: ","))
        T.check(SidebarStore.shared.layout.favorites == ["tool.resources"], "下移分组不会取消收藏")
    }

    static func snapshots(_ out: String) {
        typealias T = MOTests
        let keep = L.forceEnglish
        defer { L.forceEnglish = keep; NSApp.appearance = NSAppearance(named: .aqua) }
        let stack = ZoneStack(displayUUID: "M", zoneIndex: 0, zoneName: "左侧 1/4", rect: CGRect(x: 0, y: 0, width: 400, height: 500),
                               tabs: [
                                ZoneTab(windowID: 1, appKey: "a", app: "Chrome", title: "Docs", role: .front),
                                ZoneTab(windowID: 2, appKey: "b", app: "微信", title: "文件传输助手", role: .front),
                                ZoneTab(windowID: 3, appKey: "c", app: "Telegram", title: "Work", role: .front),
                               ], selectedID: 2)
        for (mode, appearance, english) in [("light", NSAppearance.Name.aqua, false), ("dark", NSAppearance.Name.darkAqua, false), ("en-light", NSAppearance.Name.aqua, true), ("en-dark", NSAppearance.Name.darkAqua, true)] {
            L.forceEnglish = english
            NSApp.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 8) {
                Text(english ? "Stacked zone" : "叠放的区").font(DS.title()).contrastTarget("stack219.title")
                Text(english ? "Three windows share the left zone. The tab bar switches among them." : "三扇窗口叠在左侧区。底部标签用来切换。").font(DS.sub()).foregroundColor(DS.text.secondary).contrastTarget("stack219.note")
                ZoneTabBarView(stack: stack) { _ in }
            }.padding(16).frame(width: 420).background(DS.window))
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.orderFrontRegardless()
            T.settle(0.5)
            T.contrast(host, T.pngRep(host, out + "/stack219-\(mode).png"), "叠放标签 \(mode)")
            window.orderOut(nil)
        }
        let layout = SidebarLayout(favorites: ["tool.resources", "tool.browsers"], order: [])
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            L.forceEnglish = false
            NSApp.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 6) {
                Text("收藏").font(DS.body(.semibold)).contrastTarget("sidebar219.fav")
                ForEach(SidebarCatalog.favoritePages(layout)) { page in
                    Text(page.title).font(DS.body()).contrastTarget("sidebar219.row.\(page.id.storageKey)")
                }
                Text("全部工具").font(DS.cap()).foregroundColor(DS.text.secondary).contrastTarget("sidebar219.group")
            }.padding(12).frame(width: 208, alignment: .topLeading).background(DS.sidebar))
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.orderFrontRegardless()
            T.settle(0.5)
            T.contrast(host, T.pngRep(host, out + "/sidebar219-\(mode).png"), "侧栏收藏 \(mode)")
            window.orderOut(nil)
        }
    }
}
