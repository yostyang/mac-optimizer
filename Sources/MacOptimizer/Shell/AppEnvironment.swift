// 2.22.0：统一应用环境容器与主线程严格并发辅助。
// 将分散在各模块的全局状态收敛到 AppEnvironment，供 SwiftUI 视图与测试按依赖注入使用，
// 同时保留各模块的 shared 入口兼容既有调用与测试。
import AppKit
import Foundation
import SwiftUI

/// 轻量线程安全值容器，供并发回调间安全共享可变状态。
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ initial: Value) { storage = initial }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
    @discardableResult
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return body(&storage)
    }
}

/// 轻量线程安全布尔标志，供主线程发起取消、后台扫描线程无竞态轮询。
final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    init(_ initial: Bool = false) { flag = initial }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

/// 保持与 DispatchQueue.main.async 完全一致的 RunLoop 调度时机，同时满足 Swift 6 严格并发隔离要求。
@inline(__always)
func onMainActor(_ body: @escaping @Sendable @MainActor () -> Void) {
    DispatchQueue.main.async {
        MainActor.assumeIsolated(body)
    }
}

/// 延迟在主线程执行，满足 Swift 6 严格并发隔离要求。
@inline(__always)
func onMainActor(after delay: TimeInterval, _ body: @escaping @Sendable @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        MainActor.assumeIsolated(body)
    }
}

/// 应用级依赖容器：汇聚核心状态对象，支持通过 `.environmentObject` 注入视图或构造独立测试环境。
@MainActor
final class AppEnvironment: ObservableObject {
    static let live = AppEnvironment()

    let monitor: Monitor
    let nav: Nav
    let shell: Shell
    let ui: UIState
    let alerts: BatteryAlerts
    let keepAwake: KeepAwake
    let dock: DockMode
    let display: DisplayManager
    let btBattery: BTBattery
    let energy: EnergyTracker
    let screenTime: ScreenTime
    let split: SplitController
    let work: WorkController
    let clean: CleanStore
    let uninstaller: Uninstaller
    let changes: ChangeLog
    let v19: V19Store
    let panelPrefs: PanelPrefs
    let sidebar: SidebarStore
    let footer: FooterContext
    let toast: ToastCenter
    let trio: TrioModel
    let appTraffic: AppTraffic
    let netCard: NetCard
    let speedTest: SpeedTest24
    let trafficStore: TrafficStore
    let netInfo: NetInfo
    let cleanStats: CleanStats
    let operations: OperationFeedback
    let rules: DiagnosticRulesStore
    let scenes: WorkSceneStore
    let splitNet: SplitNetStore

    init(
        monitor: Monitor = .shared,
        nav: Nav = .shared,
        shell: Shell = .shared,
        ui: UIState = .shared,
        alerts: BatteryAlerts = .shared,
        keepAwake: KeepAwake = .shared,
        dock: DockMode = .shared,
        display: DisplayManager = .shared,
        btBattery: BTBattery = .shared,
        energy: EnergyTracker = .shared,
        screenTime: ScreenTime = .shared,
        split: SplitController = .shared,
        work: WorkController = .shared,
        clean: CleanStore = .shared,
        uninstaller: Uninstaller = .shared,
        changes: ChangeLog = .shared,
        v19: V19Store = .shared,
        panelPrefs: PanelPrefs = .shared,
        sidebar: SidebarStore = .shared,
        footer: FooterContext = .shared,
        toast: ToastCenter = .shared,
        trio: TrioModel = .shared,
        appTraffic: AppTraffic = .shared,
        netCard: NetCard = .shared,
        speedTest: SpeedTest24 = .shared,
        trafficStore: TrafficStore = .shared,
        netInfo: NetInfo = .shared,
        cleanStats: CleanStats = .shared,
        operations: OperationFeedback = .shared,
        rules: DiagnosticRulesStore = .shared,
        scenes: WorkSceneStore = .shared,
        splitNet: SplitNetStore = .shared
    ) {
        self.monitor = monitor
        self.nav = nav
        self.shell = shell
        self.ui = ui
        self.alerts = alerts
        self.keepAwake = keepAwake
        self.dock = dock
        self.display = display
        self.btBattery = btBattery
        self.energy = energy
        self.screenTime = screenTime
        self.split = split
        self.work = work
        self.clean = clean
        self.uninstaller = uninstaller
        self.changes = changes
        self.v19 = v19
        self.panelPrefs = panelPrefs
        self.sidebar = sidebar
        self.footer = footer
        self.toast = toast
        self.trio = trio
        self.appTraffic = appTraffic
        self.netCard = netCard
        self.speedTest = speedTest
        self.trafficStore = trafficStore
        self.netInfo = netInfo
        self.cleanStats = cleanStats
        self.operations = operations
        self.rules = rules
        self.scenes = scenes
        self.splitNet = splitNet
    }
}
