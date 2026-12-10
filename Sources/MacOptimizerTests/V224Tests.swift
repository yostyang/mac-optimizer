import Foundation

private final class MockSceneSleepAssertion: SleepAssertion {
    private var nextID: UInt32 = 1
    func create(_ name: String) -> UInt32? {
        defer { nextID += 1 }
        return nextID
    }
    func release(_ id: UInt32) {}
}

@MainActor
enum V224Tests {
    static func tests() {
        MOTests.sec("2.24.0 诊断规则编辑器与一键工作场景")
        rulesStoreTests()
        workSceneTests()
    }

    private static func rulesStoreTests() {
        let suite = "mo.test.v224.rules.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }

        let store = DiagnosticRulesStore(defaults: ud)
        MOTests.check(store.config == DiagnosticConfig(), "规则 Store 默认与 DiagnosticConfig 一致")

        store.setThreshold(3.0)
        MOTests.check(abs(store.config.highMemoryThresholdGB - 3.0) < 0.01, "阈值可调至 3.0 GB")
        store.setThreshold(0.1)
        MOTests.check(abs(store.config.highMemoryThresholdGB - 0.5) < 0.01, "阈值下限钳制在 0.5 GB")
        store.setThreshold(99.0)
        MOTests.check(abs(store.config.highMemoryThresholdGB - 16.0) < 0.01, "阈值上限钳制在 16.0 GB")

        MOTests.check(store.addIgnored("  Docker  "), "可添加忽略应用")
        MOTests.check(!store.addIgnored("docker"), "忽略应用按大小写不敏感去重")
        MOTests.check(!store.addIgnored("   "), "空白忽略名被拒绝")
        MOTests.check(store.config.ignoredApps == ["Docker"], "忽略应用列表去重且去空白")

        let reloaded = DiagnosticRulesStore(defaults: ud)
        MOTests.check(reloaded.config.ignoredApps == ["Docker"], "规则持久化到隔离 UserDefaults")

        store.removeIgnored("Docker")
        MOTests.check(store.config.ignoredApps.isEmpty, "可移除忽略应用")

        store.setThreshold(4.0)
        store.addIgnored("Xcode")
        store.reset()
        MOTests.check(store.config == DiagnosticConfig(), "恢复默认清空自定义规则")
    }

    private static func workSceneTests() {
        let suite = "mo.test.v224.scenes.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }

        let ka = KeepAwake(defaults: ud)
        let dock = DockMode(defaults: ud)
        dock.observe = false
        dock.assertion = MockSceneSleepAssertion()
        dock.readPower = { true }
        dock.readExternal = { true }
        let v19 = V19Store()
        let charge = ChargeClient()
        defer {
            if ka.on { ka.toggle() }
            if dock.enabled { dock.setEnabled(false) }
        }

        let scenes = WorkSceneStore()
        scenes.keepAwakeProvider = { ka }
        scenes.dockProvider = { dock }
        scenes.v19Provider = { v19 }
        scenes.chargeProvider = { charge }

        MOTests.check(scenes.commandItems().count == 3, "未切换前命令列表含 3 个工作场景")
        MOTests.check(scenes.commandItems("带鱼屏").map(\.id) == ["scene.ultrawide"], "命令搜索可按关键词命中带鱼屏场景")

        v19.setAlertsEnabled(true)
        let focusMsg = scenes.apply(.focus)
        let focusOK = scenes.active == .focus && !v19.settings.alertsOn && focusMsg.contains("会议专注模式") && (MOTests.ciSubset || ka.on)
        MOTests.check(focusOK, "会议专注模式开启常亮并静音提醒", focusMsg)
        MOTests.check(scenes.commandItems().contains { $0.id == "scene.undo" }, "切换后命令列表出现撤销项")

        let undoMsg = scenes.undo()
        MOTests.check(scenes.active == nil && !ka.on && v19.settings.alertsOn && scenes.undoSnapshot == nil && undoMsg.contains("撤销"),
                      "一键撤销恢复切换前状态", undoMsg)

        _ = scenes.apply(.ultrawide)
        MOTests.check(scenes.active == .ultrawide && !ka.on && dock.enabled, "外接带鱼屏办公开启接显示器模式并关闭常亮")
        _ = scenes.apply(.battery)
        MOTests.check(scenes.active == .battery && !ka.on && !dock.enabled, "外出离电续航关闭常亮与接显示器模式")
        _ = scenes.undo()
        MOTests.check(dock.enabled && scenes.active == nil, "撤销外出离电续航可恢复接显示器模式")
        dock.setEnabled(false)
    }
}
