// 2.22.0：AppEnvironment 单例收敛与并发原语（AtomicFlag / LockedBox / onMainActor）自检。
import Foundation

@MainActor
enum V222Tests {
    static func tests() {
        typealias T = MOTests

        T.sec("2.22.0 AppEnvironment 与并发原语")
        let env = AppEnvironment.live
        T.check(env.monitor === Monitor.shared && env.nav === Nav.shared && env.shell === Shell.shared, "AppEnvironment.live 汇聚核心状态单例")
        T.check(env.work === WorkController.shared && env.split === SplitController.shared && env.clean === CleanStore.shared, "AppEnvironment.live 覆盖分区与清理状态")

        let customKeepAwake = KeepAwake(defaults: UserDefaults(suiteName: "mo.v222.\(getpid())")!)
        let isolated = AppEnvironment(keepAwake: customKeepAwake)
        T.check(isolated.keepAwake === customKeepAwake && isolated.keepAwake !== KeepAwake.shared, "AppEnvironment 支持注入独立测试实例")

        let flag = AtomicFlag()
        T.check(!flag.value, "AtomicFlag 默认 false")
        flag.value = true
        T.check(flag.value, "AtomicFlag 读写生效")

        let box = LockedBox(0)
        let grp = DispatchGroup()
        for _ in 0..<8 {
            grp.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for _ in 0..<50 { box.withLock { $0 += 1 } }
                grp.leave()
            }
        }
        grp.wait()
        T.check(box.value == 400, "LockedBox 并发累加无竞态丢数", "got \(box.value)")

        var ranOnMain = false
        onMainActor { ranOnMain = Thread.isMainThread }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        T.check(ranOnMain, "onMainActor 在主线程执行且兼容 RunLoop 调度")
    }
}
