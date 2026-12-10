// 2.19.4：点图标要激活已经在运行的应用，再 raise 那一扇。
// 微信和 QQ 接受 AXRaise，但应用不在前面时窗口仍留在后面。只检查 raised 列表的测试会漏掉这个。
import AppKit
import SwiftUI

/// 站在微信 / QQ 的位置：AXRaise 会返回成功，但只有先激活这个进程，窗口才会到最前面。不会启动应用。
@MainActor
final class NeedsActivateWorld: WorkWindowListing, WorkWindowMoving, ZoneWindowRaising, ZoneAppActivating {
    var windows: [LiveWindow] = []
    var frames: [UInt32: CGRect] = [:]
    var moves: [(UInt32, CGRect)] = []
    var raised: [UInt32] = []
    var activated: [pid_t] = []
    var launched = false
    /// 这些进程只 AXRaise 时不会压过当前应用。
    var needsActivate: Set<pid_t> = []
    /// 进程还在，即使某一扇窗口已经关了。用来确认「激活了应用」不能冒充「窗口还在」。
    var running: Set<pid_t> = []
    var activePID: pid_t = 0
    var frontID: UInt32 = 0
    private var readyPID: pid_t = 0

    func liveWindows() -> [LiveWindow] {
        windows.compactMap { w in
            guard let f = frames[w.id] else { return nil }
            var c = w
            c.frame = f
            return c
        }
    }
    func currentFrame(id: UInt32) -> CGRect? { frames[id] }
    func move(id: UInt32, to frame: CGRect) -> CGRect? {
        guard frames[id] != nil else { return nil }
        moves.append((id, frame))
        frames[id] = frame
        return frame
    }
    func add(_ w: LiveWindow) {
        windows.append(w)
        frames[w.id] = w.frame
        running.insert(w.pid)
    }
    func activate(pid: pid_t) -> Bool {
        guard running.contains(pid) else { return false }
        activated.append(pid)
        activePID = pid
        readyPID = pid
        return true
    }
    func raise(id: UInt32) -> Bool {
        guard frames[id] != nil, let pid = windows.first(where: { $0.id == id })?.pid else {
            readyPID = 0
            return false
        }
        raised.append(id)
        let ignored = needsActivate.contains(pid) && readyPID != pid
        readyPID = 0
        if !ignored {
            frontID = id
            activePID = pid
        }
        return true
    }
}

@MainActor
enum V2194Tests {
    static func tests() {
        typealias T = MOTests
        let keep = L.forceEnglish
        L.forceEnglish = false
        defer { L.forceEnglish = keep }

        T.sec("2.19.4 先激活应用，再提到前面；只 AXRaise 盖不住微信和 QQ")
        var order: [String] = []
        let sequenced = ZoneFrontSequence.bring(id: 2, pid: 12, raise: { id in
            order.append("raise \(id)")
            return true
        }, activate: { pid in
            order.append("activate \(pid)")
            return true
        })
        T.check(sequenced && order == ["activate 12", "raise 2"], "点击顺序是先激活已在运行的应用，再 raise 这一扇", order.joined(separator: " → "))
        order = []
        let noPID = ZoneFrontSequence.bring(id: 9, pid: 0, raise: { _ in
            order.append("raise")
            return false
        }, activate: { _ in
            order.append("activate")
            return true
        })
        T.check(!noPID && order == ["raise"], "没有进程号时不激活，也不会因此去启动")

        let screen = SplitDisplay(uuid: "M", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        let suite = "mo.v2194.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        let prefs = SplitPrefs(ud)
        prefs.setCustom([25, 50, 25], for: "M")
        prefs.setRowPercents([50, 50], column: 2, for: "M")
        let tiles = ZoneTiles.current(displays: [screen], prefs: prefs, primaryHeight: 900)
        let upper = tiles.first { $0.name == "右侧 1/4 上方" }!
        let world = NeedsActivateWorld()
        world.add(LiveWindow(id: 1, pid: 11, appKey: "com.tencent.xinWeChat", appName: "微信", title: "文件传输助手", frame: upper.rect, displayUUID: "M"))
        world.add(LiveWindow(id: 2, pid: 12, appKey: "com.tencent.qq", appName: "QQ", title: "消息", frame: upper.rect, displayUUID: "M"))
        world.needsActivate = [11, 12]
        world.frontID = 1
        world.activePID = 11
        let c = WorkController(listing: world, mover: world, defaults: ud)
        c.screensProvider = { FakeScreens([screen], 900) }
        c.prefsProvider = { prefs }
        let shown = c.refreshObservedTabs()
        guard let stack = shown.first else {
            T.check(false, "微信和 QQ 占住同一格时准备图标条")
            return
        }
        let tabOrder = stack.tabs.map(\.windowID)
        T.check(shown.count == 1 && tabOrder == [1, 2] && stack.selectedID == 1, "微信在前、QQ 在后，图标顺序按先看见的排")
        _ = world.raise(id: 2)
        T.check(world.frontID == 1 && world.activated.isEmpty && world.raised.last == 2 && !world.launched, "只 AXRaise 时 QQ 的动作被接受，窗口仍留在微信后面")

        let frames = world.frames
        let raisedBefore = world.raised.count
        let switched = c.selectTab(2, in: stack.id)
        T.check(world.frontID == 2 && world.activePID == 12 && world.activated == [12] && world.raised.count == raisedBefore + 1 && world.raised.last == 2, "点 QQ 图标会先激活 QQ，再把那一扇提到前面")
        T.check(switched.contains("QQ") && c.stacks[0].tabs.map(\.windowID) == tabOrder && c.stacks[0].selectedID == 2 && world.frames == frames && world.moves.isEmpty && !world.launched, "这次点击不移动图标条、不重排，也不改窗口位置")
        let again = c.selectTab(1, in: stack.id)
        T.check(world.frontID == 1 && world.activePID == 11 && world.activated == [12, 11] && c.stacks[0].tabs.map(\.windowID) == tabOrder && c.stacks[0].selectedID == 1 && world.frames == frames && world.moves.isEmpty, "再点微信，同样激活并切回那一扇，顺序仍不变")
        T.check(again.contains("微信") && !world.launched, "两次切换都没有启动应用")

        world.frames[2] = nil
        let stayed = c.stacks[0].selectedID
        let missed = c.selectTab(2, in: stack.id)
        T.check(missed.contains("没能") && c.stacks[0].selectedID == stayed && c.stacks[0].tabs.map(\.windowID) == tabOrder && world.frontID == 1 && !world.launched, "窗口已经不在时，激活还在运行的应用也不算切换成功")

        T.sec("2.19.4 本来就会跟着 AXRaise 的应用，点击同样会激活")
        let browsers = NeedsActivateWorld()
        browsers.add(LiveWindow(id: 3, pid: 21, appKey: "com.google.Chrome", appName: "Chrome", title: "Docs", frame: upper.rect, displayUUID: "M"))
        browsers.add(LiveWindow(id: 4, pid: 22, appKey: "com.microsoft.edgemac", appName: "Edge", title: "Mail", frame: upper.rect, displayUUID: "M"))
        browsers.frontID = 3
        browsers.activePID = 21
        _ = browsers.raise(id: 4)
        T.check(browsers.frontID == 4 && browsers.activated.isEmpty, "Chrome 这一类只 raise 就能到前面")
        browsers.frontID = 3
        browsers.activePID = 21
        let b = WorkController(listing: browsers, mover: browsers, defaults: ud)
        b.screensProvider = { FakeScreens([screen], 900) }
        b.prefsProvider = { prefs }
        let browserStack = b.refreshObservedTabs()
        guard let browser = browserStack.first else {
            T.check(false, "Chrome 和 Edge 占住同一格时准备图标条")
            return
        }
        let browserOrder = browser.tabs.map(\.windowID)
        _ = b.selectTab(4, in: browser.id)
        T.check(browsers.frontID == 4 && browsers.activated == [22] && b.stacks[0].tabs.map(\.windowID) == browserOrder && browsers.moves.isEmpty && !browsers.launched, "点 Edge 仍会激活那个已打开的应用，并且不重排")
        T.check(ZoneRailLayout.showDelay == 0 && ZoneRailLayout.hideDelay == 0.45 && ZoneRailLayout.dockClearance == 16 && ZoneRailLayout.hotThickness == 44, "唤出、停留和左缘让位都保持 2.19.3")
    }
}
