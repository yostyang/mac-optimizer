import Foundation
import AppKit
@preconcurrency import UserNotifications
import Darwin

// MARK: - 设置（全部持久化，打扰型功能默认关闭）
struct BatterySettings: Codable, Equatable {
    var alertsOn = false
    var lowThresholds: [Int] = [20, 10]
    var upperOn = true; var upper = 80
    var plugOn = true; var unplugOn = true; var fullOn = true
    var sounds: [String: String] = ["plug": "Pop", "unplug": "Bottle", "upper": "Glass", "full": "Hero", "low": "Sosumi"]
    var criticalGlow = false; var criticalLevel = 5
    var deviceAlertsOn = false; var deviceLow = 15
    var drainAlertsOn = false
    var energyTracking = true
    var menuIndicator = "cpu"   // cpu / score / battery
    var calibrationReminderOn = true
    var calibrationIntervalDays = 30
    var weeklyCycleAuditOn = true
    var weeklyCycleThreshold = 4

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alertsOn = try c.decodeIfPresent(Bool.self, forKey: .alertsOn) ?? false
        lowThresholds = try c.decodeIfPresent([Int].self, forKey: .lowThresholds) ?? [20, 10]
        upperOn = try c.decodeIfPresent(Bool.self, forKey: .upperOn) ?? true
        upper = try c.decodeIfPresent(Int.self, forKey: .upper) ?? 80
        plugOn = try c.decodeIfPresent(Bool.self, forKey: .plugOn) ?? true
        unplugOn = try c.decodeIfPresent(Bool.self, forKey: .unplugOn) ?? true
        fullOn = try c.decodeIfPresent(Bool.self, forKey: .fullOn) ?? true
        sounds = try c.decodeIfPresent([String: String].self, forKey: .sounds) ?? ["plug": "Pop", "unplug": "Bottle", "upper": "Glass", "full": "Hero", "low": "Sosumi"]
        criticalGlow = try c.decodeIfPresent(Bool.self, forKey: .criticalGlow) ?? false
        criticalLevel = try c.decodeIfPresent(Int.self, forKey: .criticalLevel) ?? 5
        deviceAlertsOn = try c.decodeIfPresent(Bool.self, forKey: .deviceAlertsOn) ?? false
        deviceLow = try c.decodeIfPresent(Int.self, forKey: .deviceLow) ?? 15
        drainAlertsOn = try c.decodeIfPresent(Bool.self, forKey: .drainAlertsOn) ?? false
        energyTracking = try c.decodeIfPresent(Bool.self, forKey: .energyTracking) ?? true
        menuIndicator = try c.decodeIfPresent(String.self, forKey: .menuIndicator) ?? "cpu"
        calibrationReminderOn = try c.decodeIfPresent(Bool.self, forKey: .calibrationReminderOn) ?? true
        calibrationIntervalDays = try c.decodeIfPresent(Int.self, forKey: .calibrationIntervalDays) ?? 30
        weeklyCycleAuditOn = try c.decodeIfPresent(Bool.self, forKey: .weeklyCycleAuditOn) ?? true
        weeklyCycleThreshold = try c.decodeIfPresent(Int.self, forKey: .weeklyCycleThreshold) ?? 4
    }

    static let key = "battery.settings"
    static func load(_ d: UserDefaults = .standard) -> BatterySettings {
        guard let data = d.data(forKey: key), let s = try? JSONDecoder().decode(BatterySettings.self, from: data) else { return BatterySettings() }
        return s
    }
    func save(_ d: UserDefaults = .standard) { if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: BatterySettings.key) } }
    static let soundChoices = ["Pop", "Bottle", "Glass", "Hero", "Ping", "Purr", "Submarine", "Tink", "Sosumi", "Funk", "无声"]
}

enum AlertEvent: Equatable {
    case plugged, unplugged, upper(Int), full, low(Int, critical: Bool)
    case deviceLow(String, Int), deviceFull(String)
    case drain(String, Double)
    case calibrationDue(Int)
    case calibrationDone(String)
    case weeklyCycleAnomaly(String)
    var soundKey: String {
        switch self { case .plugged: return "plug"; case .unplugged: return "unplug"; case .upper: return "upper"; case .full, .calibrationDone: return "full"; case .low, .deviceLow, .drain, .calibrationDue, .weeklyCycleAnomaly: return "low"; case .deviceFull: return "full" }
    }
    var text: (String, String) {
        switch self {
        case .plugged: return ("已接通电源", "开始充电")
        case .unplugged: return ("已断开电源", "正在使用电池")
        case .upper(let p): return ("电量已到 \(p)%", "可以拔掉电源，减少电池损耗")
        case .full: return ("电池已充满", "可以拔掉电源了")
        case .low(let p, let c): return (c ? "电量严重不足：\(p)%" : "电量低于 \(p)%", "请尽快接上电源")
        case .deviceLow(let n, let p): return ("\(n) 电量低", "剩余 \(p)%，记得充电")
        case .deviceFull(let n): return ("\(n) 已充满", "电量 100%")
        case .drain(let n, let wh): return ("\(n) 耗电异常", String(format: "过去一小时用了约 %.1f Wh，明显高于平时", wh))
        case .calibrationDue(let days): return ("建议做一次满充校准", "已连续 \(days) 天未满充，可在电池页一键满充校准，减少电量估算偏移")
        case .calibrationDone(let summary): return ("满充校准已完成", summary)
        case .weeklyCycleAnomaly(let summary): return ("电池循环周检异常", summary + "，建议检查充电设置或系统电池状态")
        }
    }
}

/// 纯逻辑：根据电量变化给出提醒；带回差，同一阈值不会反复提醒
struct AlertEngine {
    static let hysteresis = 3
    var armedLow: Set<Int> = []
    var upperArmed = true, fullArmed = true
    var lastAC: Bool? = nil
    var devLowArmed: [String: Bool] = [:], devFullArmed: [String: Bool] = [:]

    mutating func update(level: Int, onAC: Bool, settings s: BatterySettings) -> [AlertEvent] {
        var out: [AlertEvent] = []
        if let was = lastAC, was != onAC {
            if onAC, s.plugOn { out.append(.plugged) }
            if !onAC, s.unplugOn { out.append(.unplugged) }
        }
        let first = lastAC == nil
        lastAC = onAC
        let ts = Set(s.lowThresholds.filter { $0 > 0 && $0 < 100 })
        if first { armedLow = ts.filter { level > $0 }; upperArmed = level < s.upper; fullArmed = level < 100 }
        armedLow.formIntersection(ts)
        // 重新武装：充电中或电量回升到阈值 + 回差以上
        for t in ts where onAC || level >= t + AlertEngine.hysteresis { armedLow.insert(t) }
        if !onAC {
            let crossed = ts.filter { level <= $0 && armedLow.contains($0) }
            if let t = crossed.min() {
                out.append(.low(t, critical: s.criticalGlow && t <= s.criticalLevel))
                armedLow.subtract(ts.filter { level <= $0 })   // 一次跌过多个阈值只提醒最低的那个
            }
        }
        if level <= s.upper - AlertEngine.hysteresis { upperArmed = true }
        if s.upperOn, onAC, level >= s.upper, s.upper < 100, upperArmed { out.append(.upper(s.upper)); upperArmed = false }
        if level <= 100 - 5 { fullArmed = true }
        if s.fullOn, onAC, level >= 100, fullArmed { out.append(.full); fullArmed = false }
        return out
    }
    mutating func devices(_ ds: [DeviceBattery], settings s: BatterySettings) -> [AlertEvent] {
        var out: [AlertEvent] = []
        for d in ds {
            if d.percent >= s.deviceLow + 5 { devLowArmed[d.name] = true }
            if devLowArmed[d.name] == nil { devLowArmed[d.name] = d.percent > s.deviceLow }
            if d.percent <= s.deviceLow, devLowArmed[d.name] == true { out.append(.deviceLow(d.name, d.percent)); devLowArmed[d.name] = false }
            if d.percent <= 95 { devFullArmed[d.name] = true }
            if devFullArmed[d.name] == nil { devFullArmed[d.name] = d.percent < 100 }
            if d.percent >= 100, devFullArmed[d.name] == true { out.append(.deviceFull(d.name)); devFullArmed[d.name] = false }
        }
        return out
    }
}

// MARK: - 应用耗电记录（每分钟采样一次 proc_pid_rusage 的 ri_energy_nj，按小时汇总存盘）
struct EnergyStore: Codable, Equatable {
    /// 小时序号（epoch/3600） -> 应用 -> 焦耳
    var hours: [Int: [String: Double]] = [:]
    /// 2.8：采样覆盖（旧文件没有这些字段，解码为 nil，界面按小时推断并注明）
    var sampled: [Int: Int]? = nil      // 小时序号 -> 该小时成功采样的分钟数
    var firstSample: Double? = nil      // 首次有效采样（epoch 秒）
    var lastSample: Double? = nil       // 最新一次写入（epoch 秒）
    static let keepHours = 31 * 24
    /// 记录一次成功采样（不论有没有应用耗电，都说明这一分钟有覆盖）
    mutating func markSampled(at date: Date) {
        let h = Int(date.timeIntervalSince1970 / 3600)
        var m = sampled ?? [:]
        m[h, default: 0] = min(60, (m[h] ?? 0) + 1)
        sampled = m
        if firstSample == nil { firstSample = date.timeIntervalSince1970 }
        lastSample = date.timeIntervalSince1970
    }
    mutating func add(_ app: String, joules: Double, at date: Date) {
        guard joules > 0 else { return }
        let h = Int(date.timeIntervalSince1970 / 3600)
        hours[h, default: [:]][app, default: 0] += joules
    }
    mutating func prune(now: Date) {
        let cut = Int(now.timeIntervalSince1970 / 3600) - EnergyStore.keepHours
        hours = hours.filter { $0.key > cut }
        if let s = sampled { sampled = s.filter { $0.key > cut } }
        // 每小时只保留前 30 个应用，控制文件大小
        for (h, m) in hours where m.count > 30 { hours[h] = Dictionary(uniqueKeysWithValues: m.sorted { $0.value > $1.value }.prefix(30).map { ($0.key, $0.value) }) }
    }
    enum Range: String, CaseIterable { case day = "24 小时", week = "7 天", month = "30 天" }
    struct Row: Identifiable, Equatable { var id: String { app }; let app: String; let joules: Double; let series: [Double] }
    /// 汇总：24 小时按小时 24 个点，7/30 天按天
    func summary(_ r: Range, now: Date) -> [Row] {
        let nowH = Int(now.timeIntervalSince1970 / 3600)
        let (buckets, size): (Int, Int) = r == .day ? (24, 1) : (r == .week ? 7 : 30, 24)
        let start = nowH - buckets * size + 1
        var per: [String: [Double]] = [:]
        for (h, m) in hours where h >= start && h <= nowH {
            let idx = (h - start) / size
            for (a, j) in m { per[a, default: [Double](repeating: 0, count: buckets)][idx] += j }
        }
        return per.map { Row(app: $0.key, joules: $0.value.reduce(0, +), series: $0.value) }.sorted { $0.joules > $1.joules }
    }
    /// 异常耗电：上一个完整小时 > 3 × 近 7 天小时平均，且超过 0.5 Wh
    func abnormal(now: Date) -> [(String, Double)] {
        let last = Int(now.timeIntervalSince1970 / 3600) - 1
        guard let m = hours[last] else { return [] }
        var out: [(String, Double)] = []
        for (a, j) in m where j > 1800 {
            let prior = (last - 168..<last).compactMap { hours[$0]?[a] }
            let avg = prior.reduce(0, +) / 168
            if prior.count >= 6, j > avg * 3 { out.append((a, j / 3600)) }
        }
        return out
    }
}

@MainActor
final class EnergyTracker: ObservableObject {
    static let shared = EnergyTracker()
    @Published private(set) var store = EnergyStore()
    @Published private(set) var live: [(app: String, watts: Double)] = []
    private final class SamplerState: @unchecked Sendable {
        var prev: [Int32: UInt64] = [:]
        var prevT = Date()
        var names: [Int32: String] = [:]
        var lastSave = Date()
    }
    private let sampler = SamplerState()
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "energy", qos: .background)
    private var lastHourChecked = 0
    var onDrain: ((String, Double) -> Void)?
    nonisolated(unsafe) static var fileURL: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacOptimizer")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("energy.json")
    }()
    private nonisolated static let respFn: (@convention(c) (Int32) -> Int32)? = {
        dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: (@convention(c) (Int32) -> Int32).self) }
    }()

    func start(interval: TimeInterval = 60) {
        guard timer == nil else { return }
        if let d = try? Data(contentsOf: EnergyTracker.fileURL), let s = try? JSONDecoder().decode(EnergyStore.self, from: d) { store = s }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: interval, leeway: .seconds(10))
        let state = sampler
        t.setEventHandler { [weak self] in Self.runSample(state: state, target: self) }
        timer = t; t.resume()
    }
    func stop() { timer?.cancel(); timer = nil; save() }
    func sampleNow() {
        let state = sampler
        q.async { [weak self] in Self.runSample(state: state, target: self) }
    }
    nonisolated func save() {
        if Thread.isMainThread {
            let s = MainActor.assumeIsolated { self.store }
            Self.writeStore(s)
        } else {
            onMainActor { [weak self] in
                guard let self else { return }
                let snapshot = self.store
                self.q.async { Self.writeStore(snapshot) }
            }
        }
    }
    nonisolated private static func writeStore(_ s: EnergyStore) {
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: EnergyTracker.fileURL, options: .atomic) }
    }
    nonisolated private static func appName(_ pid: Int32, state: SamplerState) -> String {
        if let n = state.names[pid] { return n }
        let owner = EnergyTracker.respFn?(pid) ?? pid
        var n = ""
        if let a = NSRunningApplication(processIdentifier: owner > 0 ? owner : pid), let ln = a.localizedName { n = ln }
        if n.isEmpty { var b = [CChar](repeating: 0, count: 256); proc_name(owner > 0 ? owner : pid, &b, 256); n = String(cString: b) }
        if n.isEmpty { n = "pid \(pid)" }
        state.names[pid] = n; return n
    }
    nonisolated private static func runSample(state: SamplerState, target: EnergyTracker?) {
        let n = proc_listallpids(nil, 0); guard n > 0 else { return }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * 4)))
        let now = Date(); let dt = now.timeIntervalSince(state.prevT)
        var cur: [Int32: UInt64] = [:]; var perApp: [String: Double] = [:]
        for pid in pids.prefix(max(0, got)) where pid > 0 {
            var ri = rusage_info_v6()
            let r = withUnsafeMutablePointer(to: &ri) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
            guard r == 0 else { continue }
            cur[pid] = ri.ri_energy_nj
            if let p = state.prev[pid], ri.ri_energy_nj > p + 1_000_000 { perApp[appName(pid, state: state), default: 0] += Double(ri.ri_energy_nj - p) / 1e9 }   // 只为有耗电的进程解析名称
        }
        state.names = state.names.filter { cur[$0.key] != nil }
        let hadPrev = !state.prev.isEmpty
        state.prev = cur; state.prevT = now
        guard hadPrev, dt > 0 else { return }
        let liveRows = Array(perApp.map { (app: $0.key, watts: $0.value / dt) }.sorted { $0.watts > $1.watts }.prefix(8))
        let perAppSnapshot = perApp
        let shouldSave = now.timeIntervalSince(state.lastSave) > 600
        if shouldSave { state.lastSave = now }
        onMainActor {
            guard let target else { return }
            for (a, j) in perAppSnapshot { target.store.add(a, joules: j, at: now) }
            target.store.markSampled(at: now)
            target.store.prune(now: now)
            target.live = liveRows
            let h = Int(now.timeIntervalSince1970 / 3600)
            if h != target.lastHourChecked { if target.lastHourChecked != 0 { for (a, wh) in target.store.abnormal(now: now) { target.onDrain?(a, wh) } }; target.lastHourChecked = h }
            if shouldSave {
                let snapshot = target.store
                target.q.async { Self.writeStore(snapshot) }
            }
        }
    }
}

// MARK: - 提醒发送
@MainActor
final class BatteryAlerts: ObservableObject {
    static let shared = BatteryAlerts()
    /// 可注入存储：测试实例用独立 suite，写不进去用户的真实设置
    let defaults: UserDefaults
    @Published var settings: BatterySettings { didSet { settings.save(defaults); if settings.alertsOn && !oldValue.alertsOn { requestAuth() } } }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = BatterySettings.load(defaults)
    }
    /// 2.16 N4：系统通知权限（只读取，不主动切换）。nil = 还没读到
    @Published var permission: UNAuthorizationStatus?
    var engine = AlertEngine()
    private var drainLast: [String: Date] = [:]
    var sink: ((AlertEvent) -> Void)?    // 测试用

    func requestAuth() {
        guard !MOTests.active, Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in onMainActor { self.refreshPermission() } }
    }
    func refreshPermission() {
        guard !MOTests.active, Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().getNotificationSettings { st in
            let auth = st.authorizationStatus
            onMainActor { self.permission = auth }
        }
    }
    /// 提醒开启时的系统权限说明：只有系统确实允许才说「已生效」
    static func permissionNote(_ p: UNAuthorizationStatus?) -> (text: String, blocked: Bool) {
        switch p {
        case .authorized?, .provisional?: return ("系统通知已允许，提醒已生效", false)
        case .denied?: return ("系统设置里没有允许本应用发通知：提醒不会弹出", true)
        case .notDetermined?: return ("还没有获得系统通知授权：首次提醒前系统会询问", true)
        default: return ("正在读取系统通知权限…", false)
        }
    }
    static let lastCalReminderKey = "battery.calibration.lastReminderAt"
    static let lastWeeklyAuditKey = "battery.weeklyAudit.lastReminderAt"
    func handle(_ x: Snapshot, history: BatteryHistoryStore? = nil, now: Date = Date()) {
        let s = settings
        guard s.alertsOn else { return }
        var evs: [AlertEvent] = []
        if let lvl = x.battery { evs += engine.update(level: lvl, onAC: x.onAC, settings: s) }
        if s.deviceAlertsOn { evs += engine.devices(x.devices, settings: s) }
        let histStore = history ?? BatteryHistory.shared.store
        if s.calibrationReminderOn, !BatteryCalibration.shared.isActive,
           let dueDays = histStore.calibrationDueDays(
               limitEnabled: ChargeClient.shared.st.settings.enabled,
               intervalDays: s.calibrationIntervalDays,
               now: now
           ) {
            let last = defaults.double(forKey: Self.lastCalReminderKey)
            let nowTs = now.timeIntervalSince1970
            if last == 0 || nowTs - last >= 7 * 86400 {
                defaults.set(nowTs, forKey: Self.lastCalReminderKey)
                evs.append(.calibrationDue(dueDays))
            }
        }
        if s.weeklyCycleAuditOn,
           let audit = histStore.weeklyAudit(snapshot: x, cycleThreshold: s.weeklyCycleThreshold, now: now),
           audit.isAbnormal {
            let last = defaults.double(forKey: Self.lastWeeklyAuditKey)
            let nowTs = now.timeIntervalSince1970
            if last == 0 || nowTs - last >= 7 * 86400 {
                defaults.set(nowTs, forKey: Self.lastWeeklyAuditKey)
                evs.append(.weeklyCycleAnomaly(audit.summaryText))
            }
        }
        evs.forEach(fire)
    }
    func fireCalibrationDone(_ result: CalibrationResult) {
        guard settings.alertsOn else { return }
        fire(.calibrationDone(result.summaryText))
    }
    func drain(_ app: String, _ wh: Double) {
        guard settings.alertsOn, settings.drainAlertsOn else { return }
        if let d = drainLast[app], Date().timeIntervalSince(d) < 6 * 3600 { return }
        drainLast[app] = Date(); fire(.drain(app, wh))
    }
    func fire(_ e: AlertEvent) {
        if let sink { sink(e); return }
        guard Bundle.main.bundleIdentifier != nil else { return }
        let (t, b) = e.text
        let c = UNMutableNotificationContent(); c.title = t; c.body = b
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        if let snd = settings.sounds[e.soundKey], snd != "无声" { NSSound(named: snd)?.play() }
        if case .low(let p, true) = e { Overlay.showGlow(level: p) }
    }
}

enum SystemPanes {
    static func battery() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!) }
}
