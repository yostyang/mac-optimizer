import Foundation
import AppKit

extension MOTests {
    static func v241Tests() {
        sec("2.4.1 启动时恢复常亮与接显示器模式")
        let name = "mo-v241-" + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        let a = KeepAwake(defaults: d)
        a.toggle(); check(a.on && d.bool(forKey: KeepAwake.key), "点常亮后保存开启状态")
        a.stop(); check(!a.on && d.bool(forKey: KeepAwake.key) && !KeepAwake.systemSeesAssertion(), "退出时只释放断言，保存的状态仍是开启")
        let dock = DockMode(defaults: d); dock.observe = false; dock.assertion = MockAssertion()
        dock.readPower = { true }; dock.readExternal = { true }
        dock.setEnabled(true); dock.setEnabled(false)
        d.set(true, forKey: DockMode.key)
        let b = KeepAwake(defaults: d), dock2 = DockMode(defaults: d); dock2.observe = false
        b.readPower = { true }
        let mock = MockAssertion(); dock2.assertion = mock; dock2.readPower = { true }; dock2.readExternal = { true }
        LaunchRestore.run(keepAwake: b, dock: dock2)
        check(b.on && KeepAwake.systemSeesAssertion(), "重新启动后按保存状态重新持有常亮断言")
        settle(1.2)
        check(b.on && KeepAwake.systemSeesAssertion(), "恢复后持续持有（1 秒后仍在，不会立即释放）")
        check(dock2.active, "重新启动后按保存状态恢复接显示器模式断言")
        b.toggle(); check(!b.on && !d.bool(forKey: KeepAwake.key) && !KeepAwake.systemSeesAssertion(), "再点关闭并保存")
        let c = KeepAwake(defaults: d); c.readPower = { true }; LaunchRestore.run(keepAwake: c, dock: dock2)
        check(!c.on && !KeepAwake.systemSeesAssertion(), "保存为关闭时启动不创建常亮断言")
        dock2.setEnabled(false)
        let dock3 = DockMode(defaults: d); dock3.observe = false; dock3.assertion = MockAssertion(); dock3.readPower = { true }; dock3.readExternal = { true }
        LaunchRestore.run(keepAwake: c, dock: dock3)
        check(!dock3.active, "接显示器模式保存为关闭时启动不创建断言")

        sec("常亮拔电自动暂停与插电自动恢复")
        let pdName = "mo-ka-battery-" + UUID().uuidString
        let pd = UserDefaults(suiteName: pdName)!
        defer { pd.removePersistentDomain(forName: pdName) }
        var acNow = true
        let ka = KeepAwake(defaults: pd)
        ka.readPower = { acNow }
        check(ka.pauseOnBattery, "默认开启拔掉电源自动暂停常亮")
        ka.toggle()
        check(ka.on && !ka.pausedOnBattery && KeepAwake.systemSeesAssertion(), "插电开启常亮后立即持有断言")
        ka.handlePower(onAC: true)
        check(ka.on && !ka.pausedOnBattery, "持续插电期间保持常亮")
        acNow = false
        ka.handlePower(onAC: false)
        check(!ka.on && ka.pausedOnBattery && ka.savedOn && !KeepAwake.systemSeesAssertion(), "拔掉电源自动释放常亮断言但保留用户开启意图")
        acNow = true
        ka.handlePower(onAC: true)
        check(ka.on && !ka.pausedOnBattery && KeepAwake.systemSeesAssertion(), "重新插电自动恢复常亮断言")
        acNow = false
        ka.handlePower(onAC: false)
        check(!ka.on && ka.pausedOnBattery, "再次拔电自动暂停")
        ka.toggle()
        check(!ka.on && !ka.pausedOnBattery && !ka.savedOn, "暂停态下手动关闭常亮可彻底取消开启意图")
        ka.handlePower(onAC: true)
        check(!ka.on && !ka.pausedOnBattery, "彻底关闭后重新插电不会误恢复")

        // 电池状态下手动点击开启应尊重用户当次操作，不立刻被下一次电池采样掐断
        acNow = false
        ka.toggle()
        check(ka.on && !ka.pausedOnBattery && KeepAwake.systemSeesAssertion(), "拔电后手动点击开启常亮立即生效")
        ka.handlePower(onAC: false)
        check(ka.on && !ka.pausedOnBattery, "拔电后手动开启的临时常亮不被后续电池采样立刻掐断")
        ka.stop()

        // 冷启动恢复时若当前在用电池，应进入暂停态而非持有断言
        let kaBoot = KeepAwake(defaults: pd)
        kaBoot.readPower = { false }
        kaBoot.restore()
        check(!kaBoot.on && kaBoot.pausedOnBattery && kaBoot.savedOn && !KeepAwake.systemSeesAssertion(), "用电池冷启动恢复常亮时自动保持暂停")
        kaBoot.pauseOnBattery = false
        check(kaBoot.on && !kaBoot.pausedOnBattery && KeepAwake.systemSeesAssertion(), "关闭拔电自动暂停选项后立即恢复常亮")
        kaBoot.handlePower(onAC: false)
        check(kaBoot.on && !kaBoot.pausedOnBattery, "关闭选项后拔电不再自动暂停")
        kaBoot.toggle()
        check(!kaBoot.on && !kaBoot.savedOn && !KeepAwake.systemSeesAssertion(), "测试结束清理常亮断言")
    }
}
