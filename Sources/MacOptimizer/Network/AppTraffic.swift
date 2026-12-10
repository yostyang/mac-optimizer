// 2.4 网络：按应用真实字节（nettop）、64 位网卡计数器、TUN 去重与后台流量历史（从 Records/V24.swift 拆出）。
import AppKit
import Foundation
import SystemConfiguration

// MARK: - 接口计数器（64 位，sysctl NET_RT_IFLIST2）
enum IfCounters {
    static func read() -> [String: (UInt64, UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
        var out: [String: (UInt64, UInt64)] = [:]
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                let ml = Int(hdr.ifm_msglen)
                if ml <= 0 { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let h2 = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    var nb = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(h2.ifm_index), &nb) != nil {
                        out[String(cString: nb)] = (h2.ifm_data.ifi_ibytes, h2.ifm_data.ifi_obytes)
                    }
                }
                off += ml
            }
        }
        return out
    }
    /// 物理网卡：en*（Wi-Fi/有线/雷雳），不含 utun（VPN 隧道）、桥接、AWDL、回环
    static func isPhysical(_ n: String) -> Bool { n.hasPrefix("en") }
    static func physicalTotal(_ m: [String: (UInt64, UInt64)]) -> (UInt64, UInt64) {
        m.filter { isPhysical($0.key) }.values.reduce((0, 0)) { ($0.0 &+ $1.0, $0.1 &+ $1.1) }
    }
    /// 计数器变小（重启、网卡重建）时这一段记为未知，不补数
    static func delta(_ now: UInt64, _ prev: UInt64) -> UInt64? { now >= prev ? now - prev : nil }
}

// MARK: - TUN 检测：utun 上有非链路本地 IPv4，或默认路由走 utun
enum TunDetect {
    static func active(addrs: [(name: String, ipv4: String)], primary: String) -> Bool {
        if primary.hasPrefix("utun") { return true }
        return addrs.contains { $0.name.hasPrefix("utun") && !$0.ipv4.isEmpty && !$0.ipv4.hasPrefix("169.254.") }
    }
    static func systemAddrs() -> [(name: String, ipv4: String)] {
        var out: [(String, String)] = []
        var ifs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifs) == 0, let first = ifs else { return [] }
        defer { freeifaddrs(first) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            if let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                out.append((String(cString: a.pointee.ifa_name), String(cString: host)))
            }
            p = a.pointee.ifa_next
        }
        return out
    }
    static func primaryInterface() -> String {
        let g = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return g?["PrimaryInterface"] as? String ?? ""
    }
    static func system() -> Bool { active(addrs: systemAddrs(), primary: primaryInterface()) }
}

// MARK: - nettop 解析与按应用去重
struct ProcBytes: Equatable { var name: String; var pid: Int32; var inB: UInt64; var outB: UInt64 }
enum NetTop {
    /// 解析 `nettop -P -L 1 -n -x -J bytes_in,bytes_out` 输出：「进程名.pid,入,出,」
    static func parse(_ csv: String) -> [Int32: ProcBytes] {
        var out: [Int32: ProcBytes] = [:]
        for line in csv.split(separator: "\n") {
            var f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            while f.last == "" { f.removeLast() }
            guard f.count >= 3, let o = UInt64(f[f.count - 1]), let i = UInt64(f[f.count - 2]) else { continue }
            let ident = f[0..<(f.count - 2)].joined(separator: ",")
            guard let dot = ident.lastIndex(of: "."), let pid = Int32(ident[ident.index(after: dot)...]) else { continue }
            out[pid] = ProcBytes(name: String(ident[..<dot]), pid: pid, inB: i, outB: o)
        }
        return out
    }
    static func run(_ type: String) -> String { ProcessRunner.run("/usr/bin/nettop", ["-P", "-L", "1", "-n", "-x", "-t", type, "-J", "bytes_in,bytes_out"]).out }
    static let vpnNames = ["letsvpn", "鹊桥", "clash", "mihomo", "sing-box", "surge", "stash", "v2ray", "xray", "shadowrocket", "quantumult", "loon", "hiddify", "nekoray", "tailscale", "wireguard", "openvpn"]
    static func looksLikeVPN(_ n: String) -> Bool { let l = n.lowercased(); return vpnNames.contains { l.contains($0) } }
}
struct ProcDelta: Equatable { var key: String; var name: String; var physIn: UInt64 = 0; var physOut: UInt64 = 0; var tunIn: UInt64 = 0; var tunOut: UInt64 = 0
    var inB: UInt64 { physIn + tunIn }; var outB: UInt64 { physOut + tunOut } }
struct AppBytes: Identifiable, Equatable, Codable { var id: String { name }; var name: String; var inB: UInt64; var outB: UInt64; var total: UInt64 { inB + outB } }
enum TrafficDedup {
    /// TUN 开着时，应用的流量先进 utun，VPN 进程再把同样的数据（加密后）从物理网卡发出去。
    /// 把这个转发进程找出来单列，不计入应用合计，避免同一份流量算两遍。
    static func forwarder(_ ds: [ProcDelta], tun: Bool) -> String? {
        guard tun else { return nil }
        // 已知 VPN 客户端：开 TUN 时它在物理网卡上的流量基本都是替应用转发的
        if let k = ds.filter({ NetTop.looksLikeVPN($0.name) && ($0.physIn + $0.physOut) > 0 && ($0.tunIn + $0.tunOut) * 10 <= ($0.physIn + $0.physOut) })
            .max(by: { ($0.physIn + $0.physOut) < ($1.physIn + $1.physOut) }) { return k.key }
        let tunTotal = ds.reduce(UInt64(0)) { $0 + $1.tunIn + $1.tunOut }
        guard tunTotal > 0 else { return nil }
        let cands = ds.filter { d in
            let phys = d.physIn + d.physOut, t = d.tunIn + d.tunOut
            return phys >= tunTotal / 2 && t * 10 <= phys
        }.sorted { ($0.physIn + $0.physOut) > ($1.physIn + $1.physOut) }
        return cands.first?.key
    }
    static func apps(_ ds: [ProcDelta], tun: Bool) -> (apps: [AppBytes], forwarder: AppBytes?) {
        let f = forwarder(ds, tun: tun)
        var m: [String: AppBytes] = [:]
        var fw: AppBytes?
        for d in ds where d.inB + d.outB > 0 {
            if d.key == f { fw = AppBytes(name: d.name, inB: d.inB, outB: d.outB); continue }
            var a = m[d.name] ?? AppBytes(name: d.name, inB: 0, outB: 0); a.inB += d.inB; a.outB += d.outB; m[d.name] = a
        }
        return (m.values.sorted { $0.total > $1.total }, fw)
    }
}

/// 进程归属：Helper 进程算到所在 App 名下
enum ProcName {
    /// 带启动时间：进程号被复用时重新解析
    private static let cache = LockedBox<[Int32: (start: Date?, name: String)]>([:])
    static func appName(pid: Int32, fallback: String) -> String {
        let start = startTime(pid)
        if let hit = cache.withLock({ c -> String? in
            if let entry = c[pid], entry.start == start { return entry.name }
            return nil
        }) { return hit }
        let p = PidPath.path(pid)
        var n = fallback.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if !p.isEmpty { let o = ProcDescribe.owner(path: p); if o.bundlePath != nil { n = o.name } }
        if let a = NSRunningApplication(processIdentifier: pid), a.activationPolicy == .regular, let ln = a.localizedName { n = ProcDescribe.short(ln) }
        cache.withLock { c in
            if c.count > 500 { c = [:] }
            c[pid] = (start, n)
        }
        return n
    }
    static func startTime(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard n == Int32(MemoryLayout<proc_bsdinfo>.size) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
    }
}

// MARK: - 采样器：一次采样得到按进程增量
struct RawSample { var phys: [Int32: ProcBytes]; var tun: [Int32: ProcBytes]; var ifPhys: (UInt64, UInt64)?; var tunOn: Bool; var at: Date }
struct SampleDelta { var procs: [ProcDelta]; var totalIn: UInt64?; var totalOut: UInt64?; var seconds: Double; var tunOn: Bool; var at: Date }
enum TrafficDiff {
    /// 同一 pid 两次读数相减；新出现的进程如果是上次采样后才启动的，它的全部计数都属于这段时间；
    /// 其余新进程（不知道起点）跳过，不猜。计数变小（pid 复用）也跳过。
    static func diff(prev: RawSample, cur: RawSample, startTime: (Int32) -> Date? = ProcName.startTime, name: (Int32, String) -> String = { ProcName.appName(pid: $0, fallback: $1) }) -> SampleDelta {
        var ds: [Int32: ProcDelta] = [:]
        func add(_ m: [Int32: ProcBytes], _ pm: [Int32: ProcBytes], tun: Bool) {
            for (pid, c) in m {
                var di: UInt64 = 0, dout: UInt64 = 0
                if let p = pm[pid], p.name == c.name {
                    guard c.inB >= p.inB, c.outB >= p.outB else { continue }
                    di = c.inB - p.inB; dout = c.outB - p.outB
                } else if let st = startTime(pid), st >= prev.at {
                    di = c.inB; dout = c.outB
                } else { continue }
                if di == 0 && dout == 0 { continue }
                var d = ds[pid] ?? ProcDelta(key: "\(c.name).\(pid)", name: name(pid, c.name))
                if tun { d.tunIn += di; d.tunOut += dout } else { d.physIn += di; d.physOut += dout }
                ds[pid] = d
            }
        }
        add(cur.phys, prev.phys, tun: false); add(cur.tun, prev.tun, tun: true)
        var ti: UInt64?, to: UInt64?
        if let a = cur.ifPhys, let b = prev.ifPhys { ti = IfCounters.delta(a.0, b.0); to = IfCounters.delta(a.1, b.1) }
        return SampleDelta(procs: Array(ds.values), totalIn: ti, totalOut: to, seconds: max(0.001, cur.at.timeIntervalSince(prev.at)), tunOn: cur.tunOn || prev.tunOn, at: cur.at)
    }
}

// MARK: - 流量历史（分钟总量 24 小时、分钟按应用 60 分钟、小时按应用 30 天）
struct TMinute: Codable, Equatable { var t: Int64; var i: UInt64; var o: UInt64; var tun: Bool = false }
struct THour: Codable, Equatable { var t: Int64; var i: UInt64; var o: UInt64; var apps: [String: [UInt64]] }
struct TMinuteApps: Codable, Equatable { var t: Int64; var apps: [String: [UInt64]] }
struct TrafficRecent: Codable { var minutes: [TMinute] = []; var minuteApps: [TMinuteApps] = []; var currentHour: THour? }
enum TrafficRange: Int, CaseIterable, Identifiable {
    case minute1 = 1, hour1 = 60, day1 = 1440, day7 = 10080, day30 = 43200
    var id: Int { rawValue }
    var title: String { switch self { case .minute1: return "1 分钟"; case .hour1: return "1 小时"; case .day1: return "24 小时"; case .day7: return "7 天"; case .day30: return "30 天" } }
}
@MainActor
final class TrafficHistory: ObservableObject {
    static var shared = TrafficHistory()
    @Published private(set) var minutes: [TMinute] = []
    @Published private(set) var minuteApps: [TMinuteApps] = []
    @Published private(set) var hours: [THour] = []
    @Published var saveError = ""
    var dir: URL
    var lastSave = Date.distantPast
    var dirty = false
    static let maxAppsPerMinute = 12, maxAppsPerHour = 30
    init(dir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacOptimizer")) {
        self.dir = dir; load()
    }
    var recentURL: URL { dir.appendingPathComponent("traffic-recent.json") }
    var hoursURL: URL { dir.appendingPathComponent("traffic-hours.json") }
    func load() {
        if let d = try? Data(contentsOf: recentURL), let r = try? JSONDecoder().decode(TrafficRecent.self, from: d) {
            minutes = r.minutes; minuteApps = r.minuteApps
            if let h = r.currentHour { hours.append(h) }
        }
        if let d = try? Data(contentsOf: hoursURL), let h = try? JSONDecoder().decode([THour].self, from: d) {
            let cur = hours; hours = h.filter { x in !cur.contains { $0.t == x.t } } + cur
            hours.sort { $0.t < $1.t }
        }
    }
    func save(force: Bool = true) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let r = TrafficRecent(minutes: minutes, minuteApps: minuteApps, currentHour: hours.last)
            try JSONEncoder().encode(r).write(to: recentURL, options: .atomic)
            try JSONEncoder().encode(Array(hours.dropLast())).write(to: hoursURL, options: .atomic)
            lastSave = Date(); dirty = false; saveError = ""
        } catch {
            dirty = true
            saveError = "流量历史未保存：\(error.localizedDescription)"
        }
    }
    static func trim(_ apps: [String: [UInt64]], max n: Int) -> [String: [UInt64]] {
        guard apps.count > n else { return apps }
        let sorted = apps.sorted { ($0.value[0] + $0.value[1]) > ($1.value[0] + $1.value[1]) }
        var out = Dictionary(uniqueKeysWithValues: sorted.prefix(n).map { ($0.key, $0.value) })
        var other = out["其他"] ?? [0, 0]
        for (k, v) in sorted.dropFirst(n) where k != "其他" { other[0] += v[0]; other[1] += v[1] }
        out["其他"] = other; return out
    }
    /// 记一笔：总量用物理网卡计数（TUN 时不会把隧道和物理网卡重复相加），按应用用去重后的进程增量
    func add(totalIn: UInt64?, totalOut: UInt64?, apps: [AppBytes], tun: Bool, at: Date) {
        let m = Int64(at.timeIntervalSince1970 / 60), h = m / 60
        if let ti = totalIn, let to = totalOut {
            if let k = minutes.lastIndex(where: { $0.t == m }) { minutes[k].i += ti; minutes[k].o += to; minutes[k].tun = minutes[k].tun || tun }
            else { minutes.append(TMinute(t: m, i: ti, o: to, tun: tun)); minutes.sort { $0.t < $1.t } }
        }
        var ma = minuteApps.last(where: { $0.t == m }) ?? TMinuteApps(t: m, apps: [:])
        var hr = hours.last(where: { $0.t == h }) ?? THour(t: h, i: 0, o: 0, apps: [:])
        hr.i += totalIn ?? 0; hr.o += totalOut ?? 0
        for a in apps where a.total > 0 {
            var v = ma.apps[a.name] ?? [0, 0]; v[0] += a.inB; v[1] += a.outB; ma.apps[a.name] = v
            var w = hr.apps[a.name] ?? [0, 0]; w[0] += a.inB; w[1] += a.outB; hr.apps[a.name] = w
        }
        ma.apps = Self.trim(ma.apps, max: Self.maxAppsPerMinute); hr.apps = Self.trim(hr.apps, max: Self.maxAppsPerHour)
        if let k = minuteApps.lastIndex(where: { $0.t == m }) { minuteApps[k] = ma } else { minuteApps.append(ma); minuteApps.sort { $0.t < $1.t } }
        let rolled = hours.last.map { $0.t != h } ?? false
        if let k = hours.lastIndex(where: { $0.t == h }) { hours[k] = hr } else { hours.append(hr); hours.sort { $0.t < $1.t } }
        prune(now: at); dirty = true
        if !MOTests.active && (rolled || at.timeIntervalSince(lastSave) >= 600) { save() }
    }
    func prune(now: Date) {
        let m = Int64(now.timeIntervalSince1970 / 60)
        minutes.removeAll { $0.t <= m - 1440 }
        minuteApps.removeAll { $0.t <= m - 60 }
        hours.removeAll { $0.t <= m / 60 - 720 }
    }
    /// 图表：每个点是该时段平均速率（字节/秒）；没有记录的时段为 nil（画成空档，不补线）
    func series(_ r: TrafficRange, now: Date = Date()) -> [(down: Double?, up: Double?)] {
        let m = Int64(now.timeIntervalSince1970 / 60)
        switch r {
        case .minute1, .hour1:
            let idx = Dictionary(minutes.map { ($0.t, $0) }, uniquingKeysWith: { a, _ in a })
            let n = r == .minute1 ? 1 : 60
            return ((m - Int64(n) + 1)...m).map { t in idx[t].map { (Double($0.i) / 60, Double($0.o) / 60) } ?? (nil, nil) }
        case .day1:
            let idx = Dictionary(minutes.map { ($0.t, $0) }, uniquingKeysWith: { a, _ in a })
            return stride(from: m - 1439, through: m, by: 10).map { start in
                let xs = (start..<(start + 10)).compactMap { idx[$0] }
                return xs.isEmpty ? (nil, nil) : (Double(xs.reduce(0) { $0 + $1.i }) / Double(xs.count * 60), Double(xs.reduce(0) { $0 + $1.o }) / Double(xs.count * 60))
            }
        case .day7, .day30:
            let h = m / 60, n = Int64(r.rawValue / 60)
            let idx = Dictionary(hours.map { ($0.t, $0) }, uniquingKeysWith: { a, _ in a })
            return ((h - n + 1)...h).map { t in idx[t].map { (Double($0.i) / 3600, Double($0.o) / 3600) } ?? (nil, nil) }
        }
    }
    func totals(_ r: TrafficRange, now: Date = Date()) -> (inB: UInt64, outB: UInt64, coveredMinutes: Int) {
        let m = Int64(now.timeIntervalSince1970 / 60)
        if r.rawValue <= 1440 {
            let xs = minutes.filter { $0.t > m - Int64(r.rawValue) }
            return (xs.reduce(0) { $0 + $1.i }, xs.reduce(0) { $0 + $1.o }, xs.count)
        }
        let xs = hours.filter { $0.t > m / 60 - Int64(r.rawValue / 60) }
        return (xs.reduce(0) { $0 + $1.i }, xs.reduce(0) { $0 + $1.o }, xs.count * 60)
    }
    func apps(_ r: TrafficRange, now: Date = Date()) -> [AppBytes] {
        let m = Int64(now.timeIntervalSince1970 / 60)
        var acc: [String: [UInt64]] = [:]
        let src: [[String: [UInt64]]] = r.rawValue <= 60
            ? minuteApps.filter { $0.t > m - Int64(r.rawValue) }.map(\.apps)
            : hours.filter { $0.t > m / 60 - Int64(max(1, r.rawValue / 60)) }.map(\.apps)
        for d in src { for (k, v) in d { var a = acc[k] ?? [0, 0]; a[0] += v[0]; a[1] += v[1]; acc[k] = a } }
        return acc.map { AppBytes(name: $0.key, inB: $0.value[0], outB: $0.value[1]) }.sorted { $0.total > $1.total }
    }
    func recentTrend(_ n: Int = 30, now: Date = Date()) -> [Double] {
        series(.hour1, now: now).suffix(n).map { $0.down ?? 0 }
    }
    var hasData: Bool { !minutes.isEmpty || !hours.isEmpty }
    #if MO_TESTS
    func inject(minutes: [TMinute], minuteApps: [TMinuteApps], hours: [THour]) { self.minutes = minutes; self.minuteApps = minuteApps; self.hours = hours }
    #endif
}

// MARK: - 后台采样器（默认每 60 秒一次；按应用面板打开时每 2 秒一次）
@MainActor
final class AppTraffic: ObservableObject {
    static var shared = AppTraffic()
    @Published private(set) var live: [AppBytes] = []          // 每秒字节（速率）
    @Published private(set) var liveForwarder: AppBytes?
    @Published private(set) var liveTotal: (Double, Double)?   // 物理网卡每秒字节
    @Published private(set) var tunOn = false
    @Published private(set) var updated: Date?
    @Published private(set) var liveSeries: [(Double, Double)] = []
    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "traffic.background"); reschedule() } }
    var history: TrafficHistory { TrafficHistory.shared }
    private let readerBox = LockedBox<@Sendable () -> RawSample>({ AppTraffic.systemRead() })
    var reader: @Sendable () -> RawSample {
        get { readerBox.value }
        set { readerBox.value = newValue }
    }
    private let prevBox = LockedBox<RawSample?>(nil)
    private var liveViewers = 0
    private var timer: DispatchSourceTimer?
    private var interval: TimeInterval = 0
    private let q = DispatchQueue(label: "mo.traffic", qos: .utility)
    static let backgroundInterval: TimeInterval = 60, liveInterval: TimeInterval = 2
    private(set) var sampleCount = 0
    init() { enabled = UserDefaults.standard.object(forKey: "traffic.background") as? Bool ?? true }
    nonisolated static func systemRead() -> RawSample {
        let tun = TunDetect.system()
        let phys = NetTop.parse(NetTop.run("external"))
        let t = tun ? NetTop.parse(NetTop.run("undefined")) : [:]
        let c = IfCounters.read()
        return RawSample(phys: phys, tun: t, ifPhys: c.isEmpty ? nil : IfCounters.physicalTotal(c), tunOn: tun, at: Date())
    }
    func start() { reschedule() }
    func addLiveViewer() {
        liveViewers += 1; reschedule()
        if !MOTests.active {
            let rBox = readerBox, pBox = prevBox
            q.async { [weak self] in
                Self.performTick(readerBox: rBox, prevBox: pBox, target: self)
            }
        }
    }
    func removeLiveViewer() { liveViewers = max(0, liveViewers - 1); reschedule() }
    func reschedule() {
        if MOTests.active { timer?.cancel(); timer = nil; interval = 0; return }   // 测试里不跑真实采样，界面用注入数据
        let want: TimeInterval = liveViewers > 0 ? Self.liveInterval : (enabled ? Self.backgroundInterval : 0)
        if want == interval && (timer != nil || want == 0) { return }
        timer?.cancel(); timer = nil; interval = want
        guard want > 0 else { prevBox.value = nil; return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + (prevBox.value == nil ? 0 : want), repeating: want, leeway: .milliseconds(Int(want * 100)))
        let rBox = readerBox, pBox = prevBox
        t.setEventHandler { [weak self] in
            Self.performTick(readerBox: rBox, prevBox: pBox, target: self)
        }
        timer = t; t.resume()
    }
    /// 采样一次（在后台队列）；第一次只建立基线
    nonisolated private static func performTick(readerBox: LockedBox<@Sendable () -> RawSample>, prevBox: LockedBox<RawSample?>, target: AppTraffic?) {
        let cur = readerBox.value()
        guard let p = prevBox.withLock({ old -> RawSample? in
            let prev = old
            old = cur
            return prev
        }) else { return }
        let d = TrafficDiff.diff(prev: p, cur: cur)
        let r = TrafficDedup.apps(d.procs, tun: d.tunOn)
        onMainActor { target?.applyComputed(d, dedup: r) }
    }
    func tick() {
        let cur = readerBox.value()
        guard let p = prevBox.withLock({ old -> RawSample? in
            let prev = old
            old = cur
            return prev
        }) else { return }
        let d = TrafficDiff.diff(prev: p, cur: cur)
        apply(d)
    }
    func apply(_ d: SampleDelta) {
        let r = TrafficDedup.apps(d.procs, tun: d.tunOn)
        onMainActor { self.applyComputed(d, dedup: r) }
    }
    private func applyComputed(_ d: SampleDelta, dedup r: (apps: [AppBytes], forwarder: AppBytes?)) {
        self.sampleCount += 1
        self.history.add(totalIn: d.totalIn, totalOut: d.totalOut, apps: r.apps, tun: d.tunOn, at: d.at)
        let s = d.seconds
        func rate(_ a: AppBytes) -> AppBytes { AppBytes(name: a.name, inB: UInt64(Double(a.inB) / s), outB: UInt64(Double(a.outB) / s)) }
        self.live = r.apps.map(rate).filter { $0.total >= 512 }; self.liveForwarder = r.forwarder.map(rate)
        if let ti = d.totalIn, let to = d.totalOut {
            self.liveTotal = (Double(ti) / s, Double(to) / s)
            if s < 10 { self.liveSeries.append((Double(ti) / s, Double(to) / s)); if self.liveSeries.count > 30 { self.liveSeries.removeFirst(self.liveSeries.count - 30) } }
        } else { self.liveTotal = nil }
        self.tunOn = d.tunOn; self.updated = d.at
    }
    func flush() { if history.dirty && !MOTests.active { history.save() } }
    /// 测试注入
    #if MO_TESTS
    func injectLive(_ apps: [AppBytes], forwarder: AppBytes?, total: (Double, Double)?, tun: Bool, series: [(Double, Double)]) {
        live = apps; liveForwarder = forwarder; liveTotal = total; tunOn = tun; liveSeries = series; updated = Date()
    }
    #endif
}

