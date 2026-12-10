// 2.19.5：性能止血（无叠放区跳过鼠标热路径、缓存分区与图标）与并发/进程加固自检。
import AppKit
import SwiftUI

@MainActor
enum V2195Tests {
    static func tests() {
        typealias T = MOTests
        let keepEn = L.forceEnglish
        let keepDock = DockAutoHide.leftOverride
        L.forceEnglish = false
        DockAutoHide.leftOverride = false
        defer {
            L.forceEnglish = keepEn
            DockAutoHide.leftOverride = keepDock
        }

        T.sec("2.19.5 无叠放区跳过指针热路径，有叠放区复用分区缓存")
        let screen = SplitDisplay(uuid: "M5", name: "内建显示器", visible: CGRect(x: 0, y: 0, width: 1440, height: 875), scale: 2)
        let suite = "mo.v2195.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        let prefs = SplitPrefs(ud)
        prefs.setCustom([25, 50, 25], for: "M5")
        prefs.setRowPercents([50, 50], column: 2, for: "M5")

        let world = NeedsActivateWorld()
        var screenReads = 0
        var prefsReads = 0
        let c = WorkController(listing: world, mover: world, defaults: ud)
        c.screensProvider = { screenReads += 1; return FakeScreens([screen], 900) }
        c.prefsProvider = { prefsReads += 1; return prefs }
        _ = c.refreshObservedTabs()
        let baseScreens = screenReads
        let basePrefs = prefsReads
        for step in 0..<20 {
            c.notePointer(CGPoint(x: CGFloat(step * 10), y: 200), from: CGPoint(x: CGFloat(max(0, step - 1) * 10), y: 200), now: Double(step))
        }
        T.check(c.stacks.isEmpty && c.pointerEvalCount == 0, "没有叠放区时，指针移动直接提前返回，不进入热区计算")
        T.check(screenReads == baseScreens && prefsReads == basePrefs, "没有叠放区时，指针移动不会读取屏幕或偏好")

        let tiles = ZoneTiles.current(displays: [screen], prefs: prefs, primaryHeight: 900)
        let upper = tiles.first { $0.name == "右侧 1/4 上方" }!
        world.add(LiveWindow(id: 101, pid: 31, appKey: "com.apple.finder", appName: "访达", title: "文稿", frame: upper.rect, displayUUID: "M5"))
        world.add(LiveWindow(id: 102, pid: 32, appKey: "com.apple.Safari", appName: "Safari", title: "首页", frame: upper.rect, displayUUID: "M5"))
        let stacks = c.refreshObservedTabs()
        T.check(stacks.count == 1, "两扇窗口占住同一格后生成叠放区")

        let afterRefreshScreens = screenReads
        let afterRefreshPrefs = prefsReads
        let hotPoint = CGPoint(x: upper.rect.minX + 10, y: upper.rect.midY)
        c.notePointer(hotPoint, from: CGPoint(x: upper.rect.minX - 20, y: upper.rect.midY), now: 100)
        T.check(c.railShownID == stacks[0].id && c.pointerEvalCount == 1, "有叠放区时划入左缘仍能立即唤出图标条")
        T.check(screenReads == afterRefreshScreens && prefsReads == afterRefreshPrefs, "指针热路径命中分区缓存，不再重复读屏幕与偏好")

        c.notePointer(CGPoint(x: 100, y: 100), from: hotPoint, now: 101)
        c.notePointer(CGPoint(x: 100, y: 100), from: CGPoint(x: 100, y: 100), now: 101 + ZoneRailLayout.hideDelay + 0.1)
        T.check(c.railShownID == nil, "离开热区超过停留时间后正常收起")

        T.sec("2.19.5 叠放图标缓存与测速取消态")
        ZoneAppIcon.clearCache()
        let finder1 = ZoneAppIcon.image(appKey: "com.apple.finder")
        let finder2 = ZoneAppIcon.image(appKey: "com.apple.finder")
        T.check(finder1 === finder2, "相同 bundle ID 复用缓存的 NSImage 实例")
        ZoneAppIcon.clearCache()

        let speed = SpeedTest24()
        speed.phase = .running
        speed.cancel()
        T.check(speed.phase == .idle, "取消进行中的测速会立刻回到空闲态而非失败态")

        T.sec("2.19.5 EnergyTracker 后台保存不阻塞")
        let tracker = EnergyTracker()
        let saved = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            tracker.save()
            saved.signal()
        }
        T.check(saved.wait(timeout: .now() + 1) == .success, "后台调用 EnergyTracker.save 不依赖主线程同步等待")
    }
}
