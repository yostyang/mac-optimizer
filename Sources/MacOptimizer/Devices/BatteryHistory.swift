import Foundation

// MARK: - P0：BMS 双口径容量偏移判定
struct BatteryBMSDrift: Equatable {
    let deltaMah: Int
    let deltaPercent: Double
    let rawPercent: Double
    let nominalPercent: Double

    /// 当标称容量（NominalChargeCapacity）显著高于实测满充容量（AppleRawMaxCapacity）≥ 2% 时，
    /// 说明长期限充导致 BMS 对满电状态的估算偏保守。
    static func evaluate(designMah: Int, fullMah: Int, nominalMah: Int, thresholdPercent: Double = 2.0) -> BatteryBMSDrift? {
        guard designMah > 0, fullMah > 0, nominalMah > fullMah else { return nil }
        let rawPct = Double(fullMah) / Double(designMah) * 100.0
        let nomPct = Double(nominalMah) / Double(designMah) * 100.0
        let deltaPct = nomPct - rawPct
        guard deltaPct >= thresholdPercent else { return nil }
        return BatteryBMSDrift(
            deltaMah: nominalMah - fullMah,
            deltaPercent: deltaPct,
            rawPercent: rawPct,
            nominalPercent: nomPct
        )
    }

    func nominalLabel(nominalMah: Int) -> String {
        String(format: "%d mAh（%.1f%%）", nominalMah, nominalPercent)
    }

    var hintText: String {
        String(format: "长期限充可能使系统估算偏低约 %.1f%%（标称仍有 %.1f%%），建议做一次满充校准。", deltaPercent, nominalPercent)
    }
}

// MARK: - P1：循环增速与健康度本地日记
struct BatteryHistoryRecord: Codable, Equatable {
    var day: String          // yyyy-MM-dd（本地时区）
    var cycles: Int
    var fullMah: Int
    var nominalMah: Int
    var designMah: Int
    var maxTemp: Double?
    var reachedFull: Bool
}

struct BatteryCycleVelocity: Equatable {
    let windowDays: Int
    let deltaCycles: Int
    let perDay: Double
    /// 近窗日均循环 ≥ 0.5 次且绝对增量 ≥ 5 次，视为偏高频损耗（折合年化 180+ 次）
    var isHigh: Bool { perDay >= 0.5 && deltaCycles >= 5 }

    var badgeText: String {
        "近 \(windowDays) 天 +\(deltaCycles)"
    }
}

struct BatteryHistoryStore: Codable, Equatable {
    var records: [BatteryHistoryRecord] = []
    var lastFullChargeAt: Double? = nil
    var lastCalibrationAt: Double? = nil

    static let keepDays = 400

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    static func parseDay(_ day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]; c.month = parts[1]; c.day = parts[2]
        return calendar.date(from: c)
    }

    /// 记录一次电池快照（每天合并为 1 条），返回是否发生重要状态变化（用于决定是否立即落盘）
    @discardableResult
    mutating func record(_ s: Snapshot, at now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let lvl = s.battery, let cycles = s.cycles else { return false }
        let key = Self.dayKey(now, calendar: calendar)
        let isFullNow = (lvl >= 99 && s.onAC) || s.batteryFullyCharged
        var importantChange = false
        if isFullNow {
            if lastFullChargeAt == nil || now.timeIntervalSince1970 - (lastFullChargeAt ?? 0) > 3600 {
                importantChange = true
            }
            lastFullChargeAt = now.timeIntervalSince1970
        }
        if let idx = records.lastIndex(where: { $0.day == key }) {
            var r = records[idx]
            if cycles > r.cycles { r.cycles = cycles; importantChange = true }
            if s.fullMah > 0 { r.fullMah = s.fullMah }
            if s.nominalMah > 0 { r.nominalMah = s.nominalMah }
            if s.designMah > 0 { r.designMah = s.designMah }
            if let t = s.batteryTemp { r.maxTemp = max(r.maxTemp ?? t, t) }
            if isFullNow { r.reachedFull = true }
            records[idx] = r
        } else {
            records.append(BatteryHistoryRecord(
                day: key,
                cycles: cycles,
                fullMah: s.fullMah,
                nominalMah: s.nominalMah,
                designMah: s.designMah,
                maxTemp: s.batteryTemp,
                reachedFull: isFullNow
            ))
            records.sort { $0.day < $1.day }
            if records.count > Self.keepDays {
                records.removeFirst(records.count - Self.keepDays)
            }
            importantChange = true
        }
        return importantChange
    }

    mutating func markCalibrated(at now: Date = Date()) {
        let ts = now.timeIntervalSince1970
        lastCalibrationAt = ts
        lastFullChargeAt = max(lastFullChargeAt ?? 0, ts)
    }

    /// 计算最近 windowDays 天内的循环增速；样本跨度不足 7 天时不输出伪趋势
    func velocity(days windowDays: Int = 30, now: Date = Date(), calendar: Calendar = .current) -> BatteryCycleVelocity? {
        guard let latest = records.last, let latestDate = Self.parseDay(latest.day, calendar: calendar) else { return nil }
        guard let cutoff = calendar.date(byAdding: .day, value: -windowDays, to: latestDate) else { return nil }
        let cutoffKey = Self.dayKey(cutoff, calendar: calendar)
        guard let earliest = records.first(where: { $0.day >= cutoffKey }),
              let earliestDate = Self.parseDay(earliest.day, calendar: calendar) else { return nil }
        let spanDays = calendar.dateComponents([.day], from: earliestDate, to: latestDate).day ?? 0
        guard spanDays >= 7 else { return nil }
        let delta = latest.cycles - earliest.cycles
        guard delta >= 0 else { return nil }
        return BatteryCycleVelocity(windowDays: spanDays, deltaCycles: delta, perDay: Double(delta) / Double(spanDays))
    }

    /// 距离上次满充或校准已经过去的天数
    func daysSinceFullCharge(now: Date = Date(), calendar: Calendar = .current) -> Int? {
        let latestFull = [lastFullChargeAt, lastCalibrationAt].compactMap { $0 }.max()
        if let ts = latestFull {
            return max(0, Int(now.timeIntervalSince1970 - ts) / 86400)
        }
        // 从未满充过：以最早记录日作为起点估算
        if let first = records.first, let d = Self.parseDay(first.day, calendar: calendar) {
            return max(0, calendar.dateComponents([.day], from: d, to: now).day ?? 0)
        }
        return nil
    }

    /// 开启充电上限且超过 intervalDays 天未满充时，返回距今天数
    func calibrationDueDays(limitEnabled: Bool, intervalDays: Int = 30, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard limitEnabled, intervalDays > 0 else { return nil }
        guard let days = daysSinceFullCharge(now: now, calendar: calendar), days >= intervalDays else { return nil }
        return days
    }

    /// 每周电池循环与容量异常核对（对比近 7 天窗口起点与当前快照）
    func weeklyAudit(
        snapshot s: Snapshot,
        cycleThreshold: Int = 4,
        capacityDropThreshold: Double = 2.0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> BatteryWeeklyAudit? {
        guard let curCycles = s.cycles else { return nil }
        let todayKey = Self.dayKey(now, calendar: calendar)
        guard let cutoff = calendar.date(byAdding: .day, value: -7, to: now) else { return nil }
        let cutoffKey = Self.dayKey(cutoff, calendar: calendar)
        // 取近 7 天内最早的一条记录作为基线
        let baseline = records.first(where: { $0.day >= cutoffKey && $0.day <= todayKey })
        let spanDays: Int
        let deltaCycles: Int
        var capDrop: Double? = nil
        if let base = baseline, let baseDate = Self.parseDay(base.day, calendar: calendar) {
            spanDays = max(1, calendar.dateComponents([.day], from: baseDate, to: now).day ?? 1)
            deltaCycles = max(0, curCycles - base.cycles)
            if s.designMah > 0, base.fullMah > 0, s.fullMah > 0 {
                let basePct = Double(base.fullMah) / Double(s.designMah) * 100.0
                let curPct = Double(s.fullMah) / Double(s.designMah) * 100.0
                let drop = basePct - curPct
                if drop > 0 { capDrop = drop }
            }
        } else {
            spanDays = 0
            deltaCycles = 0
        }
        var reasons: [String] = []
        if deltaCycles >= max(1, cycleThreshold) {
            reasons.append("近 \(spanDays) 天新增 \(deltaCycles) 次循环（偏快）")
        }
        if let drop = capDrop, drop >= capacityDropThreshold {
            reasons.append(String(format: "实测最大容量较 %d 天前下降 %.1f%%", spanDays, drop))
        }
        let badCond = s.batteryCondition == "建议维修"
        if badCond {
            reasons.append("系统健康状态为「建议维修」")
        }
        // 样本不足 5 天且无异常时不输出伪周报
        guard !reasons.isEmpty || spanDays >= 5 else { return nil }
        return BatteryWeeklyAudit(
            spanDays: spanDays,
            deltaCycles: deltaCycles,
            capacityDropPercent: capDrop,
            abnormalCondition: badCond,
            reasons: reasons
        )
    }
}

struct BatteryWeeklyAudit: Equatable {
    let spanDays: Int
    let deltaCycles: Int
    let capacityDropPercent: Double?
    let abnormalCondition: Bool
    let reasons: [String]
    var isAbnormal: Bool { !reasons.isEmpty }
    var summaryText: String { reasons.joined(separator: "；") }
}

@MainActor
final class BatteryHistory: ObservableObject {
    static let shared = BatteryHistory()
    @Published private(set) var store = BatteryHistoryStore()
    private var lastSave = Date.distantPast
    private let q = DispatchQueue(label: "battery.history", qos: .utility)
    nonisolated(unsafe) static var fileURL: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacOptimizer")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("battery_history.json")
    }()

    init() {
        if let d = try? Data(contentsOf: Self.fileURL),
           let s = try? JSONDecoder().decode(BatteryHistoryStore.self, from: d) {
            store = s
        }
    }

    func record(_ s: Snapshot, at now: Date = Date()) {
        guard !MOTests.active else { return }
        let changed = store.record(s, at: now)
        if changed || now.timeIntervalSince(lastSave) >= 600 {
            save(now: now)
        }
    }

    func markCalibrated(at now: Date = Date()) {
        store.markCalibrated(at: now)
        save(now: now)
    }

    func save(now: Date = Date()) {
        lastSave = now
        let snap = store
        q.async {
            if let d = try? JSONEncoder().encode(snap) {
                try? d.write(to: Self.fileURL, options: .atomic)
            }
        }
    }
}

// MARK: - P2：场景化护电池建议
struct BatteryAdvice: Equatable {
    enum Kind: Equatable { case warn, action, good, neutral }
    let kind: Kind
    let text: String
    let suggestCalibration: Bool
    var suggestSystemBatterySettings: Bool = false
}

enum BatteryAdvisor {
    static func evaluate(
        snapshot s: Snapshot,
        drift: BatteryBMSDrift?,
        velocity: BatteryCycleVelocity?,
        calibrationDueDays: Int?,
        calibrationActive: Bool,
        limitEnabled: Bool,
        keepAwakeOn: Bool,
        adapterMode: Bool = false
    ) -> BatteryAdvice {
        if let t = s.batteryTemp, t > 40 {
            let extra = keepAwakeOn ? "当前开着「保持常亮」，" : ""
            return BatteryAdvice(kind: .warn, text: "电池温度偏高（\(String(format: "%.1f°C", t))），\(extra)建议避免边充边高负载并放在通风处。", suggestCalibration: false)
        }
        if s.batteryCondition == "建议维修" {
            return BatteryAdvice(kind: .warn, text: "系统提示电池需要维修，可在系统电池设置中查看详情。", suggestCalibration: false, suggestSystemBatterySettings: true)
        }
        if limitEnabled && adapterMode {
            if let v = velocity, v.isHigh {
                return BatteryAdvice(
                    kind: .warn,
                    text: String(format: "本机仅支持断开电源（CHIE）模式，开启限充会在上限附近反复充放，近 %d 天已新增 %d 次循环（日均 %.1f 次）。建议关闭本应用充电上限，改用系统设置 › 电池。", v.windowDays, v.deltaCycles, v.perDay),
                    suggestCalibration: false,
                    suggestSystemBatterySettings: true
                )
            }
            return BatteryAdvice(
                kind: .warn,
                text: "本机无停充键（仅支持断开电源 CHIE 模式），开启限充会在上限附近反复用电池充放，持续增加循环次数。建议关闭本应用充电上限，改用系统设置 › 电池。",
                suggestCalibration: false,
                suggestSystemBatterySettings: true
            )
        }
        if calibrationActive {
            return BatteryAdvice(kind: .action, text: "正在执行满充校准：充到 100% 后静置满时长会自动恢复原充电上限。", suggestCalibration: false)
        }
        if let drift {
            return BatteryAdvice(kind: .action, text: drift.hintText, suggestCalibration: true)
        }
        if let days = calibrationDueDays {
            return BatteryAdvice(kind: .action, text: "已开启充电上限且连续 \(days) 天未满充，建议做一次满充校准以保持电量估算准确。", suggestCalibration: true)
        }
        if let v = velocity, v.isHigh {
            if limitEnabled {
                return BatteryAdvice(kind: .warn, text: String(format: "近 %d 天新增 %d 次循环（日均 %.1f 次）。桌边办公尽量插着电，限充开启时走电源直供，几乎不涨循环。", v.windowDays, v.deltaCycles, v.perDay), suggestCalibration: false)
            } else if adapterMode {
                return BatteryAdvice(kind: .warn, text: String(format: "近 %d 天新增 %d 次循环（日均 %.1f 次），损耗偏快。本机无停充键，建议桌边保持插电并使用系统设置 › 电池。", v.windowDays, v.deltaCycles, v.perDay), suggestCalibration: false, suggestSystemBatterySettings: true)
            } else {
                return BatteryAdvice(kind: .warn, text: String(format: "近 %d 天新增 %d 次循环（日均 %.1f 次），损耗偏快。建议开启 80%% 充电上限并在桌边保持插电。", v.windowDays, v.deltaCycles, v.perDay), suggestCalibration: false)
            }
        }
        if let t = s.batteryTemp, t > 38, keepAwakeOn || s.cpu > 60 {
            return BatteryAdvice(kind: .warn, text: String(format: "电池温度 %.1f°C 且当前负载较高，长时间高热会加速老化，可关闭非必要的常亮或高耗电标签页。", t), suggestCalibration: false)
        }
        if let h = s.batteryHealth, h < 80 {
            return BatteryAdvice(kind: .warn, text: "估算容量比低于 80%，可在系统电池设置中核对健康状态。", suggestCalibration: false, suggestSystemBatterySettings: true)
        }
        if s.batteryHealth != nil && s.batteryCondition == "正常" {
            if limitEnabled {
                return BatteryAdvice(kind: .good, text: "电池状态良好。桌边保持插电可走电源直供，减少循环增长。", suggestCalibration: false)
            } else if adapterMode {
                return BatteryAdvice(kind: .good, text: "电池状态良好。本机无停充键，建议优先使用系统设置 › 电池管理充电。", suggestCalibration: false)
            }
            return BatteryAdvice(kind: .good, text: "电池状态良好。可在下方管理充电上限。", suggestCalibration: false)
        }
        return BatteryAdvice(kind: .neutral, text: "部分健康信息尚未取得，可在系统电池设置中查看。", suggestCalibration: false)
    }
}
