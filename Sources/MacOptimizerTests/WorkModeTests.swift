// 2.18 工作模式与应用默认分区：保存、预览、恢复、跳过原因、撤销；指定分区并应用。
// 全部用假窗口，不碰真实辅助功能，不启动、不退出任何应用。
import AppKit
import SwiftUI

@MainActor
final class FakeWorkWorld: WorkWindowListing, WorkWindowMoving, ZoneWindowRaising {
    var windows: [LiveWindow] = []
    var frames: [UInt32: CGRect] = [:]
    var fixed: Set<UInt32> = []
    var widen: Set<UInt32> = []
    var gone: Set<UInt32> = []
    var moves: [(UInt32, CGRect)] = []
    var raised: [UInt32] = []
    func liveWindows() -> [LiveWindow] {
        windows.compactMap { w in
            guard !gone.contains(w.id), let f = frames[w.id] else { return nil }
            var c = w
            c.frame = f
            return c
        }
    }
    func currentFrame(id: UInt32) -> CGRect? { gone.contains(id) ? nil : frames[id] }
    func move(id: UInt32, to frame: CGRect) -> CGRect? {
        guard !gone.contains(id), var current = frames[id] else { return nil }
        moves.append((id, frame))
        if fixed.contains(id) { return current }
        current = frame
        if widen.contains(id) { current.size.width += 80 }
        frames[id] = current
        return current
    }
    func add(_ w: LiveWindow) { windows.append(w); frames[w.id] = w.frame }
    func raise(id: UInt32) -> Bool {
        guard !gone.contains(id), frames[id] != nil else { return false }
        raised.append(id)
        return true
    }
}

@MainActor
enum WorkModeTests {
    static func tests() {
        typealias T = MOTests
        let keepLang = L.forceEnglish
        L.forceEnglish = false
        defer { L.forceEnglish = keepLang }

        T.sec("2.18 工作模式：只保存选中的窗口")
        let screen = SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        let screens = FakeScreens([screen], 900)
        let world = FakeWorkWorld()
        let chrome = LiveWindow(id: 1, pid: 11, appKey: "com.google.Chrome", appName: "Chrome", title: "Docs", frame: CGRect(x: 100, y: 100, width: 400, height: 300), displayUUID: "M")
        let wechat = LiveWindow(id: 2, pid: 12, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: CGRect(x: 900, y: 120, width: 280, height: 400), displayUUID: "M")
        let other = LiveWindow(id: 9, pid: 19, appKey: "com.apple.mail", appName: "邮件", title: "收件箱", frame: CGRect(x: 500, y: 200, width: 300, height: 300), displayUUID: "M")
        world.add(chrome); world.add(wechat); world.add(other)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let id = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        switch WorkPlanner.capture(name: "  写作  ", selected: [1, 2], live: world.liveWindows(), displays: screens.displays, primaryHeight: 900, now: now, id: id) {
        case .failure(let e): T.check(false, "保存选中窗口", e.text(en: false))
        case .success(let layout):
            T.check(layout.name == "写作" && layout.windows.map(\.appKey) == ["com.google.Chrome", "com.tencent.xinWeChat"], "只写入选中的窗口，未选中的邮件不在布局里")
            T.check(layout.windows[0].relX == 100 && layout.windows[0].relY == 75 && layout.windows[0].width == 400, "位置相对显示器可用区域（AX）")
            T.check(world.moves.isEmpty, "保存不移动窗口")
        }
        T.check(WorkPlanner.capture(name: "  ", selected: [1], live: world.liveWindows(), displays: screens.displays, primaryHeight: 900, now: now).isFailure, "空名字不保存")
        T.check(WorkPlanner.capture(name: "写作", selected: [], live: world.liveWindows(), displays: screens.displays, primaryHeight: 900, now: now).isFailure, "没选窗口不保存，也不会因此去启动应用")
        T.check(WorkPlanner.capture(name: String(repeating: "名", count: 41), selected: [1], live: world.liveWindows(), displays: screens.displays, primaryHeight: 900, now: now).isFailure, "名字超过 40 字不保存")
        if case .failure(let e) = WorkPlanner.capture(name: "写作", selected: [1], live: world.liveWindows(), displays: screens.displays, primaryHeight: 900, now: now, existingNames: ["写作"]) {
            T.check(e.text(en: false).contains("已经有") && e.text(en: true).contains("already exists"), "重名中英都说明没有保存")
        } else { T.check(false, "重名被拒绝") }

        T.sec("2.18 工作模式：预览不移动，确认后才移动，并能撤销")
        let suite = "mo.test.work.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        let prefs = SplitPrefs(ud)
        let c = WorkController(listing: world, mover: world, defaults: ud)
        c.screensProvider = { screens }
        c.prefsProvider = { prefs }
        c.draftName = "写作"
        c.selected = [1, 2]
        T.check(c.confirmRestore().contains("先预览") && world.moves.isEmpty, "没有预览就确认：不移动")
        let saved = c.saveSelected(now: now, id: id)
        T.check(saved.contains("写作") && world.moves.isEmpty && WorkStore(ud).layouts().count == 1, "保存写入设置且不移动窗口")
        let again = WorkController(listing: world, mover: world, defaults: ud)
        again.screensProvider = { screens }
        again.prefsProvider = { prefs }
        T.check(again.store.layouts().first?.name == "写作", "换一个读取入口仍能读到")
        T.check(c.stageRestore(id).contains("将移动 2") && world.moves.isEmpty, "预览说明将要移动的数量，此时不移动")
        let before = (world.frames[1]!, world.frames[2]!)
        let done = c.confirmRestore()
        T.check(done.contains("已把") && world.moves.count == 2, "确认后才移动选中的窗口", done)
        T.check(world.frames[9] == other.frame, "未选中的窗口不动")
        T.check(c.confirmRestore().contains("先预览") && world.moves.count == 2, "同一次预览不能确认第二次")
        let undone = c.undoMove()
        T.check(world.frames[1] == before.0 && world.frames[2] == before.1 && undone.contains("已移回"), "撤销把这次恢复移回原处")
        T.check(c.undoMove().contains("没有可撤销"), "窗口移动只撤销一步")

        T.sec("2.18 工作模式：跳过原因")
        guard let layout = c.store.layout(id) else { T.check(false, "布局还在"); return }
        world.gone = [2]
        let missingApp = WorkPlanner.plan(layout: layout, displays: screens.displays, primaryHeight: 900, live: world.liveWindows())
        T.check(missingApp.steps.contains { if case .skip(.appNotRunning(_, _)) = $0 { return true }; return false }, "应用没开：跳过且不会启动")
        T.check(missingApp.movable == 1, "还在的窗口仍然可以恢复")
        world.gone = []
        world.windows[1].title = "改过的标题"
        let missingWin = WorkPlanner.plan(layout: layout, displays: screens.displays, primaryHeight: 900, live: world.liveWindows())
        if case .skip(let why) = missingWin.steps[1] {
            T.check(why.text(en: false).contains("不会新建窗口") && why.text(en: true).contains("will not be opened"), "窗口标题变了：说明找不到，不新建")
        } else { T.check(false, "标题变化应跳过") }
        world.windows[1].title = "文件传输助手"
        let goneDisplay = FakeScreens([], 900)
        let noScreen = WorkPlanner.plan(layout: layout, displays: goneDisplay.displays, primaryHeight: 900, live: world.liveWindows())
        T.check(noScreen.steps.allSatisfy { if case .skip(.displayMissing(_, _, _)) = $0 { return true }; return false }, "显示器不在当前排列：两项都跳过")
        let moved = FakeScreens([SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 200, y: 0, width: 1440, height: 875), scale: 2)], 900)
        let shifted = WorkPlanner.plan(layout: layout, displays: moved.displays, primaryHeight: 900, live: world.liveWindows())
        if case .move(_, _, _, _, let rect) = shifted.steps[0] {
            T.check(rect == CGRect(x: 300, y: 100, width: 400, height: 300), "显示器平移后按相对位置恢复", "\(rect)")
        } else { T.check(false, "平移后仍应能恢复") }
        let shrunk = FakeScreens([SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 300, height: 875), scale: 2)], 900)
        let tight = WorkPlanner.plan(layout: layout, displays: shrunk.displays, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.frameDoesNotFit(_, _, _, let saved, let nowSize)) = tight.steps[0] {
            T.check(saved.contains("1440") && nowSize.contains("300"), "放不进现在的可用区域时写明前后尺寸", "\(saved) → \(nowSize)")
        } else { T.check(false, "缩屏后应跳过") }

        var twin = chrome
        twin.id = 3
        twin.title = "Docs"
        world.add(twin)
        let ambiguous = WorkPlanner.plan(layout: layout, displays: screens.displays, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.ambiguousWindow(_, let title, let empty)) = ambiguous.steps[0] {
            T.check(title == "Docs" && !empty, "同名窗口不止一个：不猜是哪一个")
        } else { T.check(false, "同名窗口应跳过") }
        world.windows.removeAll { $0.id == 3 }
        world.frames[3] = nil

        let blank = LiveWindow(id: 4, pid: 14, appKey: "com.apple.finder", appName: "访达", title: "", frame: CGRect(x: 20, y: 40, width: 200, height: 200), displayUUID: "M")
        world.add(blank)
        let blankLayout = try! WorkPlanner.capture(name: "访达", selected: [4], live: world.liveWindows(), displays: screens.displays, primaryHeight: 900, now: now).get()
        let oneBlank = WorkPlanner.plan(layout: blankLayout, displays: screens.displays, primaryHeight: 900, live: world.liveWindows())
        T.check(oneBlank.movable == 1, "没有标题但只有一个窗口时可以恢复")
        var blank2 = blank; blank2.id = 5; world.add(blank2)
        let manyBlank = WorkPlanner.plan(layout: blankLayout, displays: screens.displays, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.ambiguousWindow(_, _, let empty)) = manyBlank.steps[0] { T.check(empty, "没有标题且有多个窗口：跳过") } else { T.check(false, "多个无标题窗口应跳过") }
        world.windows.removeAll { $0.id == 4 || $0.id == 5 }
        world.frames[4] = nil; world.frames[5] = nil

        T.sec("2.18 工作模式：不可移动、尺寸受限、撤销时窗口已关闭")
        // 先把微信挪离保存位置再标成不可移动。已经在目标上的窗口读回一致，会算成功。
        let parked = CGRect(x: 40, y: 60, width: 280, height: 400)
        world.frames[2] = parked
        world.fixed = [2]
        c.screensProvider = { screens }
        _ = c.stageRestore(id)
        let partial = c.confirmRestore()
        T.check(partial.contains("不可移动") && partial.contains("Chrome") && world.frames[2] == parked, "不可移动的窗口停在原地，其他窗口照常恢复", partial)
        _ = c.undoMove()
        T.check(world.frames[2] == parked, "撤销不动当初没移成的窗口")
        world.fixed = []
        world.frames[1] = before.0
        world.frames[2] = before.1
        world.widen = [1]
        _ = c.stageRestore(id)
        let limited = c.confirmRestore()
        T.check(limited.contains("尺寸受应用限制") && world.frames[1]!.width == 480, "尺寸受限仍算移动过，并说明原因")
        world.gone = [1]
        let undoClosed = c.undoMove()
        T.check(undoClosed.contains("已经关闭") && world.frames[2] == before.1, "撤销时已关闭的窗口说明原因，另一个仍移回")
        world.gone = []
        world.widen = []
        world.frames[1] = before.0
        world.frames[2] = before.1

        T.sec("2.18 工作模式：列表修改可撤销，且不移动窗口")
        let movesNow = world.moves.count
        c.draftName = "另一个"
        _ = c.rename(id, to: "专注")
        T.check(c.store.layout(id)?.name == "专注", "可以改名")
        T.check(c.undoLayoutEdit().contains("窗口位置没有变") && c.store.layout(id)?.name == "写作", "撤销改名")
        _ = c.deleteLayout(id)
        T.check(c.store.layouts().isEmpty, "可以删除")
        T.check(c.undoLayoutEdit().contains("没有变") && c.store.layout(id)?.name == "写作", "撤销删除把布局放回来")
        T.check(world.moves.count == movesNow, "改名、删除和它们的撤销都不移动窗口")
        ud.set(Data("nope".utf8), forKey: WorkStore.key)
        T.check(WorkStore(ud).layouts().isEmpty, "读不到的设置按空列表，不崩溃")
        T.check(ud.data(forKey: WorkStore.key) == Data("nope".utf8), "读失败时不覆盖原来的数据")

        T.sec("2.18 应用默认分区")
        ud.removePersistentDomain(forName: suite)
        prefs.setCustom([25, 50, 25], for: "M")
        T.check(prefs.setRowPercents([50, 50], column: 2, for: "M"), "右栏上下各 50%")
        let zones = prefs.zones("M", in: screen.visible)!
        T.check(zones.count == 4, "三栏且右栏拆分后是四个区")
        let axZones = zones.map { SplitLayout.toAX($0, primaryHeight: 900) }
        world.windows = []
        world.frames = [:]
        world.moves = []
        world.gone = []
        let front = chrome
        var back = chrome
        back.id = 7
        back.title = "Mail"
        back.frame = CGRect(x: 40, y: 40, width: 220, height: 220)
        world.add(front); world.add(back); world.add(wechat); world.add(other)
        let wechatZone = AppZone(appKey: wechat.appKey, appName: "微信", displayUUID: "M", displayName: "内建显示器", column: 2, half: .top)
        let notesZone = AppZone(appKey: "com.apple.Notes", appName: "备忘录", displayUUID: "M", displayName: "内建显示器", column: 2, half: .bottom)
        let chromeZone = AppZone(appKey: chrome.appKey, appName: "Chrome", displayUUID: "M", displayName: "内建显示器", column: 1, half: .whole)
        let telegram = AppZone(appKey: "ru.keepcoder.Telegram", appName: "Telegram", displayUUID: "M", displayName: "内建显示器", column: 2, half: .top)
        let qq = AppZone(appKey: "com.tencent.qq", appName: "QQ", displayUUID: "M", displayName: "内建显示器", column: 2, half: .top)
        let slack = AppZone(appKey: "com.tinyspeck.slackmacgap", appName: "Slack", displayUUID: "M", displayName: "内建显示器", column: 0, half: .whole)
        world.add(LiveWindow(id: 8, pid: 18, appKey: "com.apple.Notes", appName: "备忘录", title: "购物", frame: CGRect(x: 700, y: 80, width: 240, height: 240), displayUUID: "M"))
        let both = AppZonePlanner.plan(assignments: [chromeZone, wechatZone, notesZone], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        func movedRect(_ steps: [AppZonePlanner.Step], _ key: String) -> CGRect? {
            for s in steps where s.appKey == key { if case .move(_, let rect, _, _) = s.action { return rect } }
            return nil
        }
        T.check(movedRect(both, chrome.appKey) == axZones[1], "浏览器放到中间区，矩形就是现有布局的中区")
        T.check(movedRect(both, wechat.appKey) == axZones[2] && movedRect(both, "com.apple.Notes") == axZones[3], "右栏上、下各放一个已有的半区")
        T.check(axZones[2].intersection(axZones[3]).isNull || axZones[2].intersection(axZones[3]).width < 1, "上下两个区不叠在一起")
        if case .move(_, _, _, let extra) = both.first(where: { $0.appKey == chrome.appKey })?.action {
            T.check(extra == 1, "同一应用只移动最前面的窗口，并说明还有窗口不动")
        } else { T.check(false, "Chrome 应被移动") }
        let crowded = AppZonePlanner.plan(assignments: [wechatZone, telegram, qq], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        T.check(crowded.filter(\.isMove).count == 1, "同一个区有三个应用时只放第一个，不自动叠放")
        T.check(crowded.dropFirst().allSatisfy { if case .skip(.zoneTaken(_, _, _)) = $0.action { return true }; return false }, "后两个写明这个区已经有应用")
        let absent = AppZonePlanner.plan(assignments: [slack], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        if case .skip(let why) = absent.first?.action {
            T.check(why.text(en: false).contains("不会启动") && why.text(en: true).lowercased().contains("will not be launched"), "没打开的应用跳过且不启动")
        } else { T.check(false, "未运行的应用应跳过") }
        let whole = AppZone(appKey: wechat.appKey, appName: "微信", displayUUID: "M", displayName: "内建显示器", column: 2, half: .whole)
        let needsHalf = AppZonePlanner.plan(assignments: [whole], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.needsHalf(_)) = needsHalf.first?.action { T.check(true, "栏已拆成上下时，整栏指定会跳过并要求改成上或下") } else { T.check(false, "整栏指定应跳过") }
        prefs.setRowPercents(nil, column: 2, for: "M")
        let flat = prefs.zones("M", in: screen.visible)!
        T.check(flat.count == 3, "取消上下拆分后回到三个区")
        let needsSplit = AppZone(appKey: wechat.appKey, appName: "微信", displayUUID: "M", displayName: "内建显示器", column: 2, half: .top)
        let splitGone = AppZonePlanner.plan(assignments: [needsSplit], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.needsSplit(_, _)) = splitGone.first?.action { T.check(true, "栏不再上下拆分时，上半区指定会跳过") } else { T.check(false, "上半区指定应跳过") }
        let missingCol = AppZone(appKey: wechat.appKey, appName: "微信", displayUUID: "M", displayName: "内建显示器", column: 3, half: .whole)
        let tooFar = AppZonePlanner.plan(assignments: [missingCol], display: screen, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.columnMissing(_, let column, let columns)) = tooFar.first?.action {
            T.check(column == 4 && columns == 3, "没有那一栏时写明栏号")
        } else { T.check(false, "超出的栏应跳过") }
        prefs.setRowPercents([50, 50], column: 2, for: "M")
        let lost = AppZonePlanner.planAll(assignments: [AppZone(appKey: slack.appKey, appName: "Slack", displayUUID: "GONE", displayName: "LG", column: 0, half: .whole)], displays: screens.displays, prefs: prefs, primaryHeight: 900, live: world.liveWindows())
        if case .skip(.displayMissing(_, _)) = lost.first?.action { T.check(true, "指定所在的屏幕不在了：跳过") } else { T.check(false, "缺失的屏幕应跳过") }

        T.sec("2.18 应用默认分区：预览后应用，并可撤销")
        c.screensProvider = { screens }
        c.prefsProvider = { prefs }
        world.moves = []
        let mailBefore = world.frames[9]
        let backBefore = world.frames[7]
        T.check(c.confirmZones().contains("先预览") && world.moves.isEmpty, "分区也要先预览")
        _ = c.assign(appKey: chrome.appKey, name: "Chrome", display: screen, column: 1, half: .whole)
        _ = c.assign(appKey: wechat.appKey, name: "微信", display: screen, column: 2, half: .top)
        _ = c.assign(appKey: "com.apple.Notes", name: "备忘录", display: screen, column: 2, half: .bottom)
        T.check(c.zoneStore.forDisplay("M").count == 3 && world.moves.isEmpty, "指定本身不移动窗口")
        T.check(c.undoZoneEdit().contains("窗口位置没有变") && c.zoneStore.forDisplay("M").count == 2, "撤销上一次指定")
        _ = c.assign(appKey: "com.apple.Notes", name: "备忘录", display: screen, column: 2, half: .bottom)
        let otherStore = AppZoneStore(ud)
        T.check(otherStore.all().count == 3, "分区指定可以重新读出")
        let preview = c.stageZones(displayUUID: "M")
        T.check(preview.contains("将移动") && world.moves.isEmpty, "分区预览不移动", preview)
        let placed = c.confirmZones()
        let placedZones = prefs.zones("M", in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
        T.check(placedZones.count == 4 && world.frames[1] == placedZones[1] && world.frames[2] == placedZones[2] && world.frames[8] == placedZones[3], "确认后三个应用进入各自的区", placed)
        T.check(world.frames[7] == backBefore && world.frames[9] == mailBefore, "同一应用的另一个窗口、以及没指定的应用都不动")
        T.check(c.confirmZones().contains("先预览") && world.moves.count == 3, "分区预览也只用一次")
        _ = c.undoMove()
        T.check(world.frames[1] == front.frame && world.frames[2] == wechat.frame && world.frames[8]!.origin == CGPoint(x: 700, y: 80), "撤销分区应用")
        c.cancelZones()
        T.check(world.moves.count == 6, "取消预览不再移动（3 次应用 + 3 次撤销）")

        T.sec("2.18 文案中英都在，且不写强制退出")
        let lines = WorkSkip.samples.map { $0.text(en: false) + "\n" + $0.text(en: true) }
            + AppZoneSkip.samples.map { $0.text(en: false) + "\n" + $0.text(en: true) }
        T.check(WorkSkip.samples.allSatisfy { !$0.text(en: false).isEmpty && !$0.text(en: true).isEmpty && $0.text(en: false) != $0.text(en: true) }, "每种恢复跳过原因都有中文和英文")
        T.check(AppZoneSkip.samples.allSatisfy { !$0.text(en: false).isEmpty && !$0.text(en: true).isEmpty && $0.text(en: false) != $0.text(en: true) }, "每种分区跳过原因都有中文和英文")
        let joined = lines.joined(separator: "\n")
        T.check(!joined.contains("强制退出") && !joined.lowercased().contains("force quit") && !joined.lowercased().contains("force-quit"), "文案不包含强制退出")
        L.forceEnglish = true
        T.check(L.text("中文", "English") == "English", "英文模式走英文字符串")
        L.forceEnglish = false
        T.check(L.text("中文", "English") == "中文", "中文模式走中文字符串")
        c.draftName = "写作"
        c.selected = [1]
        _ = c.saveSelected(now: now, id: id)
        let commands = c.commandItems("工作模式")
        let movesBeforeCommand = world.moves.count
        T.check(commands.count == 1 && commands[0].title.contains("预览") && commands[0].subtitle.contains("确认后才移动"), "搜索工作模式只提供预览，不直接恢复")
        T.check(world.moves.count == movesBeforeCommand, "列出命令不移动窗口")
        T.check(c.commandItems("放到").isEmpty && c.commandItems("撤销归位").isEmpty, "工作模式命令不混进「放到」或「撤销归位」")
        ud.removePersistentDomain(forName: suite)
    }

    static func ui(_ w: NSWindow) {
        typealias T = MOTests
        T.sec("2.18 工作模式与默认分区（浅色 / 深色）")
        let split = SplitController.shared
        let suite = "mo.uitest.work.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        let keepPrefs = split.prefs, keepDriver = split.driver, keepScreens = split.screens
        let keepLang = L.forceEnglish
        L.forceEnglish = false
        let world = FakeWorkWorld()
        let screen = SplitDisplay(uuid: "T1", name: "测试屏", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        world.add(LiveWindow(id: 1, pid: 11, appKey: "com.google.Chrome", appName: "Chrome", title: "Docs", frame: CGRect(x: 80, y: 80, width: 500, height: 400), displayUUID: "T1"))
        world.add(LiveWindow(id: 2, pid: 12, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: CGRect(x: 700, y: 90, width: 360, height: 420), displayUUID: "T1"))
        world.add(LiveWindow(id: 3, pid: 13, appKey: "com.apple.Notes", appName: "备忘录", title: "购物", frame: CGRect(x: 1100, y: 100, width: 240, height: 240), displayUUID: "T1"))
        split.prefs = SplitPrefs(ud)
        split.prefs.setCustom([25, 50, 25], for: "T1")
        split.prefs.setRowPercents([50, 50], column: 2, for: "T1")
        split.driver = FakeDriver()
        split.screens = FakeScreens([screen], 900)
        let work = WorkController.shared
        let restore = work.beginTest(listing: world, mover: world, defaults: ud)
        work.screensProvider = { split.screens }
        work.prefsProvider = { split.prefs }
        defer {
            restore()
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
        Nav.shared.sel = .monitor
        T.settle(0.2)
        Nav.shared.sel = .split
        for (name, appearance) in [("浅色", NSAppearance.Name.aqua), ("深色", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            w.appearance = NSAppearance(named: appearance)
            T.settle(0.3)
            T.check(T.waitUntil(3) { T.find1(root, id: "work.section") != nil && T.find1(root, id: "zone.section") != nil }, "\(name)下工作模式和默认分区都在")
            T.check(T.waitUntil(2) { T.find1(root, id: "work.win.1") != nil && T.find1(root, id: "zone.row.com.google.Chrome") != nil }, "\(name)下能选中窗口和应用")
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        w.appearance = NSAppearance(named: .aqua)
        T.settle(0.2)
        T.find(root, id: "work.win.1")?.press()
        T.find(root, id: "work.win.2")?.press()
        work.draftName = "写作"
        T.find(root, id: "work.save")?.press()
        T.settle(0.3)
        guard let saved = work.store.layouts().first else { T.check(false, "界面保存了工作模式"); return }
        T.check(saved.windows.count == 2 && !saved.windows.contains { $0.appKey == "com.apple.Notes" }, "界面只保存点过的窗口")
        let before = (world.frames[1]!, world.frames[2]!, world.frames[3]!)
        // 刚保存时窗口就在目标上。确认会把它放回原位，坐标不变，不能据此判断没移动。先挪开再恢复。
        let parked1 = CGRect(x: 24, y: 48, width: before.0.width, height: before.0.height)
        let parked2 = CGRect(x: 36, y: 64, width: before.1.width, height: before.1.height)
        world.frames[1] = parked1
        world.frames[2] = parked2
        T.find(root, id: "work.preview.\(saved.id.uuidString)")?.press()
        T.settle(0.3)
        T.check(T.find1(root, id: "work.step.0") != nil && world.moves.isEmpty, "预览出现且还没移动")
        T.find(root, id: "work.confirm")?.press()
        T.settle(0.3)
        T.check(world.frames[1] == before.0 && world.frames[2] == before.1 && world.frames[3] == before.2, "确认后只移动选中的窗口", "1=\(world.frames[1]!) 2=\(world.frames[2]!) 3=\(world.frames[3]!)")
        T.find(root, id: "work.undo")?.press()
        T.settle(0.3)
        T.check(world.frames[1] == parked1 && world.frames[2] == parked2 && world.frames[3] == before.2, "界面可以撤销这次恢复")
        world.frames[1] = before.0
        world.frames[2] = before.1
        world.gone = [2]
        T.find(root, id: "work.preview.\(saved.id.uuidString)")?.press()
        var skipLabel = ""
        let skipShown = T.waitUntil(2) {
            skipLabel = T.find1(root, id: "work.step.1").map { T.axString($0.o, "accessibilityLabel") } ?? ""
            return skipLabel.contains("不会") || skipLabel.lowercased().contains("will not")
        }
        T.check(skipShown, "跳过原因出现在预览里", skipLabel)
        T.find(root, id: "work.cancel")?.press()
        T.check(world.frames[1] == before.0, "取消预览不移动")
        world.gone = []
        T.find(root, id: "zone.row.com.google.Chrome")?.press()
        T.settle(0.2)
        T.find(root, id: "zone.pick.1")?.press()
        T.find(root, id: "zone.row.com.tencent.xinWeChat")?.press()
        T.settle(0.2)
        T.find(root, id: "zone.pick.2")?.press()
        T.find(root, id: "zone.more")?.press()
        T.settle(0.3)
        T.check(T.find1(root, id: "zone.row.com.apple.Safari") != nil, "常用应用里可以指定还没打开的 Safari")
        T.find(root, id: "zone.apply")?.press()
        T.settle(0.3)
        let previewMoves = world.moves.count
        T.check(T.find1(root, id: "zone.step.0") != nil, "分区预览可见")
        T.check(world.moves.count == previewMoves, "分区预览不移动窗口")
        T.find(root, id: "zone.confirm")?.press()
        T.settle(0.3)
        let zones = split.prefs.zones("T1", in: screen.visible)!.map { SplitLayout.toAX($0, primaryHeight: 900) }
        T.check(world.frames[1] == zones[1] && world.frames[2] == zones[2] && world.frames[3] == before.2, "Chrome 到中区、微信到右上，备忘录不动")
        T.find(root, id: "work.undo")?.press()
        T.settle(0.3)
        T.check(world.frames[1] == before.0 && world.frames[2] == before.1, "分区应用也可以撤销")
    }

    static func snapshots(_ out: String) {
        typealias T = MOTests
        let keep = L.forceEnglish
        defer { L.forceEnglish = keep; NSApp.appearance = NSAppearance(named: .aqua) }
        for (mode, appearance, english) in [("light", NSAppearance.Name.aqua, false), ("dark", NSAppearance.Name.darkAqua, false), ("en-light", NSAppearance.Name.aqua, true), ("en-dark", NSAppearance.Name.darkAqua, true)] {
            L.forceEnglish = english
            NSApp.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: WorkFeatureGallery(english: english).frame(width: 640).background(DS.window))
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.orderFrontRegardless()
            T.settle(0.6)
            T.contrast(host, T.pngRep(host, out + "/work218-\(mode).png"), "工作模式 \(mode)")
            window.orderOut(nil)
        }
    }
}

private extension Result {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}
