import Foundation

@MainActor
enum BatteryHealthTests {
    static func tests() {
        MOTests.sec("电池健康深化（BMS 双口径 / 满充校准 / 循环增速 / 场景建议）")
        bmsDriftTests()
        historyAndVelocityTests()
        calibrationTests()
        advisorTests()
    }

    private static func bmsDriftTests() {
        // 真实案例：Design 8694, RawMax 7136 (82.1%), Nominal 7380 (84.9%) -> 差 2.8%
        let drift = BatteryBMSDrift.evaluate(designMah: 8694, fullMah: 7136, nominalMah: 7380)
        MOTests.check(drift != nil, "标称容量高于实测 ≥ 2% 时识别 BMS 偏移")
        if let drift {
            MOTests.check(drift.deltaMah == 244, "偏移毫安时计算准确", "\(drift.deltaMah) mAh")
            MOTests.check(abs(drift.deltaPercent - 2.806) < 0.05, "偏移百分比计算准确", String(format: "%.2f%%", drift.deltaPercent))
            MOTests.check(drift.nominalLabel(nominalMah: 7380).contains("7380 mAh") && drift.nominalLabel(nominalMah: 7380).contains("84.9%"), "标称容量文案准确")
        }
        // 差值不足 2% 不触发偏移提示
        MOTests.check(BatteryBMSDrift.evaluate(designMah: 8694, fullMah: 7300, nominalMah: 7380) == nil, "偏移小于 2% 时不误报")
        // 标称低于或等于实测不触发
        MOTests.check(BatteryBMSDrift.evaluate(designMah: 8694, fullMah: 7400, nominalMah: 7380) == nil, "标称不高于实测时不触发")
    }

    private static func historyAndVelocityTests() {
        var store = BatteryHistoryStore()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        // 样本跨度不足 7 天：不返回伪趋势
        var s = Snapshot(); s.battery = 80; s.onAC = true; s.cycles = 142; s.designMah = 8694; s.fullMah = 7800; s.nominalMah = 7900
        store.record(s, at: base, calendar: cal)
        s.cycles = 148
        store.record(s, at: base.addingTimeInterval(5 * 86400), calendar: cal)
        MOTests.check(store.velocity(days: 30, now: base.addingTimeInterval(5 * 86400), calendar: cal) == nil, "样本不足 7 天不输出伪增速")

        // 30 天新增 32 次循环（日均 1.07 次 -> 偏高频）
        s.cycles = 174
        let day30 = base.addingTimeInterval(30 * 86400)
        store.record(s, at: day30, calendar: cal)
        let v30 = store.velocity(days: 30, now: day30, calendar: cal)
        MOTests.check(v30 != nil && v30?.deltaCycles == 32 && v30?.isHigh == true, "30 天 +32 次循环识别为偏高频", "\(String(describing: v30))")

        // 连续 30 天未满充且开启限充 -> 触发校准到期
        let due = store.calibrationDueDays(limitEnabled: true, intervalDays: 30, now: day30, calendar: cal)
        MOTests.check(due != nil && (due ?? 0) >= 30, "限充 30 天未满充触发校准到期", "\(String(describing: due))")
        MOTests.check(store.calibrationDueDays(limitEnabled: false, intervalDays: 30, now: day30, calendar: cal) == nil, "未开限充不催促满充校准")

        // 满充或校准后重置计时
        store.markCalibrated(at: day30)
        MOTests.check(store.calibrationDueDays(limitEnabled: true, intervalDays: 30, now: day30.addingTimeInterval(5 * 86400), calendar: cal) == nil, "校准完成后重置到期计时")

        // JSON 存盘往返
        let data = try! JSONEncoder().encode(store)
        MOTests.check((try? JSONDecoder().decode(BatteryHistoryStore.self, from: data)) == store, "电池日记 JSON 存盘往返一致")
    }

    private static func calibrationTests() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        var s = Snapshot(); s.battery = 65; s.onAC = true; s.fullMah = 7136; s.nominalMah = 7380; s.designMah = 8694; s.batteryHealth = 82
        var st = CalibrationEngine.start(currentLimit: 80, currentEnabled: true, soakMinutes: 90, snapshot: s, now: t0)
        MOTests.check(st.phase == .charging && st.savedLimit == 80 && st.savedEnabled, "插电未满时启动校准进入充电阶段")

        // 中途拔电 -> 暂停
        s.onAC = false
        MOTests.check(CalibrationEngine.tick(state: &st, snapshot: s, now: t0.addingTimeInterval(300)) == .none && st.phase == .pausedUnplugged, "中途拔电自动暂停校准")

        // 重新插电 -> 恢复充电
        s.onAC = true; s.battery = 92
        MOTests.check(CalibrationEngine.tick(state: &st, snapshot: s, now: t0.addingTimeInterval(600)) == .none && st.phase == .charging, "重新插电自动恢复充电")

        // 达到 100% -> 进入满电静置（不提前结束）
        s.battery = 100; s.batteryFullyCharged = true
        let tFull = t0.addingTimeInterval(1800)
        MOTests.check(CalibrationEngine.tick(state: &st, snapshot: s, now: tFull) == .none && st.phase == .soaking, "充到 100% 后进入满电静置阶段")
        MOTests.check(st.remainingSoakMinutes(now: tFull.addingTimeInterval(30 * 60)) == 60, "静置 30 分钟后剩余 60 分钟")

        // 静置满 90 分钟 -> 完成并返回容量变化结果
        s.fullMah = 7360; s.batteryHealth = 85
        let act = CalibrationEngine.tick(state: &st, snapshot: s, now: tFull.addingTimeInterval(90 * 60))
        if case .completed(let res) = act {
            MOTests.check(res.beforeFullMah == 7136 && res.afterFullMah == 7360 && res.deltaMah == 224, "校准完成记录前后容量回弹", res.summaryText)
        } else {
            MOTests.check(false, "静置满时长后完成校准")
        }
        MOTests.check(!st.isActive, "校准完成后状态归位 idle")

        // 控制器集成测试（使用独立 UserDefaults 与 offline ChargeClient，绝不触碰真实助手/设置）
        let suite = "mo.test.cal.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!; ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        let cc = ChargeClient(caps: ChargeCaps(inhibit: .none, adapter: true, led: false))
        cc.offline = true; cc.phase = .ready; cc.st.settings.limit = 80; cc.st.settings.enabled = true
        let cal = BatteryCalibration(defaults: ud)
        var s2 = Snapshot(); s2.battery = 75; s2.onAC = true; s2.fullMah = 7136; s2.batteryHealth = 82
        cal.start(soakMinutes: 60, chargeClient: cc, snapshot: s2, now: t0)
        MOTests.check(cal.isActive && !cc.st.settings.enabled, "开始校准时临时关闭充电上限")
        cal.cancel(chargeClient: cc)
        MOTests.check(!cal.isActive && cc.st.settings.enabled && cc.st.settings.limit == 80, "取消校准时自动恢复原 80% 上限")
    }

    private static func advisorTests() {
        var s = Snapshot(); s.battery = 78; s.batteryHealth = 82; s.batteryCondition = "正常"; s.batteryTemp = 31; s.designMah = 8694; s.fullMah = 7136; s.nominalMah = 7380
        let drift = BatteryBMSDrift.evaluate(designMah: s.designMah, fullMah: s.fullMah, nominalMah: s.nominalMah)
        let adv1 = BatteryAdvisor.evaluate(snapshot: s, drift: drift, velocity: nil, calibrationDueDays: nil, calibrationActive: false, limitEnabled: true, keepAwakeOn: false)
        MOTests.check(adv1.suggestCalibration && adv1.text.contains("满充校准"), "检测到 BMS 偏移时建议满充校准")

        let highVel = BatteryCycleVelocity(windowDays: 30, deltaCycles: 32, perDay: 1.07)
        let adv2 = BatteryAdvisor.evaluate(snapshot: s, drift: nil, velocity: highVel, calibrationDueDays: nil, calibrationActive: false, limitEnabled: true, keepAwakeOn: false)
        MOTests.check(adv2.kind == .warn && adv2.text.contains("电源直供"), "高频循环且开限充（非 CHIE）时提醒桌边插电走电源直供")

        // CHIE 断电模式（adapterMode = true）开启限充：优先提醒循环增长，绝不误导说“电源直供”
        let advChieOn = BatteryAdvisor.evaluate(snapshot: s, drift: drift, velocity: highVel, calibrationDueDays: nil, calibrationActive: false, limitEnabled: true, keepAwakeOn: false, adapterMode: true)
        MOTests.check(advChieOn.kind == .warn && advChieOn.suggestSystemBatterySettings && advChieOn.text.contains("CHIE") && !advChieOn.text.contains("电源直供"), "CHIE 模式开限充时警告循环增长并建议改用系统电池设置", advChieOn.text)

        // CHIE 断电模式关闭限充 + 高频循环：不建议开启第三方 80% 限充
        let advChieOffHigh = BatteryAdvisor.evaluate(snapshot: s, drift: nil, velocity: highVel, calibrationDueDays: nil, calibrationActive: false, limitEnabled: false, keepAwakeOn: false, adapterMode: true)
        MOTests.check(advChieOffHigh.kind == .warn && advChieOffHigh.suggestSystemBatterySettings && !advChieOffHigh.text.contains("开启 80%"), "CHIE 模式未开限充且高频循环时不建议开启第三方 80% 限充", advChieOffHigh.text)

        // CHIE 断电模式关闭限充 + 正常状态：提示使用系统电池设置
        let advChieGood = BatteryAdvisor.evaluate(snapshot: s, drift: nil, velocity: nil, calibrationDueDays: nil, calibrationActive: false, limitEnabled: false, keepAwakeOn: false, adapterMode: true)
        MOTests.check(advChieGood.kind == .good && advChieGood.text.contains("系统设置 › 电池") && !advChieGood.text.contains("电源直供"), "CHIE 模式状态良好时推荐系统电池设置")

        s.batteryTemp = 42
        let adv3 = BatteryAdvisor.evaluate(snapshot: s, drift: drift, velocity: highVel, calibrationDueDays: 35, calibrationActive: false, limitEnabled: true, keepAwakeOn: true, adapterMode: true)
        MOTests.check(adv3.kind == .warn && adv3.text.contains("保持常亮"), "高温优先级最高且识别常亮状态")

        weeklyAuditTests()
    }

    private static func weeklyAuditTests() {
        var store = BatteryHistoryStore()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let base = Date(timeIntervalSince1970: 1_760_000_000)

        var s = Snapshot(); s.battery = 84; s.onAC = true; s.cycles = 238; s.designMah = 8694; s.fullMah = 7146; s.nominalMah = 7390; s.batteryCondition = "正常"
        store.record(s, at: base, calendar: cal)

        // 正常一周：+2 次循环，容量稳定 -> 不报异常
        let day6 = base.addingTimeInterval(6 * 86400)
        s.cycles = 240; s.fullMah = 7130
        let normalAudit = store.weeklyAudit(snapshot: s, cycleThreshold: 4, now: day6, calendar: cal)
        MOTests.check(normalAudit != nil && normalAudit?.isAbnormal == false, "正常一周（+2 次循环、容量稳定）不报异常")

        // 异常高频：6 天新增 5 次循环 -> 报异常
        s.cycles = 243
        let highCycleAudit = store.weeklyAudit(snapshot: s, cycleThreshold: 4, now: day6, calendar: cal)
        MOTests.check(highCycleAudit?.isAbnormal == true && highCycleAudit?.summaryText.contains("新增 5 次循环") == true, "近 7 天新增 ≥4 次循环触发异常", highCycleAudit?.summaryText ?? "")

        // 短时间突发异常：仅 2 天就新增 4 次循环 -> 立即捕获，不等满 5 天
        let day2 = base.addingTimeInterval(2 * 86400)
        s.cycles = 242
        let burstAudit = store.weeklyAudit(snapshot: s, cycleThreshold: 4, now: day2, calendar: cal)
        MOTests.check(burstAudit?.isAbnormal == true && burstAudit?.deltaCycles == 4, "2 天内突发 +4 次循环立即触发异常")

        // 容量骤降 ≥ 2%：7146 -> 6950 mAh（下降 2.25%）-> 触发异常
        s.cycles = 239; s.fullMah = 6950
        let dropAudit = store.weeklyAudit(snapshot: s, cycleThreshold: 4, now: day6, calendar: cal)
        MOTests.check(dropAudit?.isAbnormal == true && dropAudit?.summaryText.contains("下降") == true, "7 天内实测容量骤降 ≥2% 触发异常", dropAudit?.summaryText ?? "")

        // BatteryAlerts 通知触发与 7 天冷却防骚扰
        let suite = "mo.test.weekly.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!; ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        let alerts = BatteryAlerts(defaults: ud)
        alerts.settings.alertsOn = true
        alerts.settings.weeklyCycleAuditOn = true
        alerts.settings.weeklyCycleThreshold = 4
        var fired: [AlertEvent] = []
        alerts.sink = { fired.append($0) }

        s.cycles = 243; s.fullMah = 7146
        alerts.handle(s, history: store, now: day6)
        let weeklyCount1 = fired.filter { if case .weeklyCycleAnomaly = $0 { return true }; return false }.count
        MOTests.check(weeklyCount1 == 1, "首次触发电池循环周检异常发送 1 次通知")

        // 1 天内再次采样：7 天冷却期内不重复打扰
        alerts.handle(s, history: store, now: day6.addingTimeInterval(86400))
        let weeklyCount2 = fired.filter { if case .weeklyCycleAnomaly = $0 { return true }; return false }.count
        MOTests.check(weeklyCount2 == 1, "7 天冷却期内不重复推送周检异常")
    }
}
