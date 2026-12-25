import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import SystemConfiguration
import CoreAudio
import AppKit
import Darwin

// MARK: - 数据
struct ProcInfo: Identifiable, Equatable { let id: Int32; let name: String; let cpu: Double; let memMB: Double }
struct DeviceBattery: Identifiable, Equatable { var id: String { name }; let name: String; let percent: Int; let kind: String }

struct Snapshot: Equatable {
    // 静态
    var chip = ""; var ramGB = 0; var osVersion = ""; var pCores = 0; var eCores = 0; var gpuCores = 0
    // 动态
    var uptime: TimeInterval = 0
    var cpu: Double = 0; var load: [Double] = [0, 0, 0]; var cpuTemp: Double? = nil
    var gpu: Double? = nil; var gpuTemp: Double? = nil
    var memUsedGB = 0.0; var memTotalGB = 0.0; var memPressure = 1; var swapUsedGB = 0.0
    var diskTotalGB = 0.0; var diskFreeGB = 0.0
    var netIface = ""; var netKind = ""; var upBps = 0.0; var downBps = 0.0; var proxy = ""
    var fans: [Double]? = nil; var fanMin = 0.0; var fanMax = 0.0
    var battery: Int? = nil; var batteryHealth: Int? = nil; var charging = false; var onAC = false; var cycles: Int? = nil; var timeRemaining: Int? = nil
    var devices: [DeviceBattery] = []
    var batteryTemp: Double? = nil; var batteryTempSource = ""; var batteryCondition = ""; var designMah = 0; var fullMah = 0; var nominalMah = 0
    var batteryVoltageV: Double? = nil; var batteryCurrentA: Double? = nil; var batteryAdapterWatts: Double? = nil; var lowPowerMode: Bool? = nil
    var batteryInputWatts: Double?; var batteryPowerUpdated: Date?; var batteryInputSource = ""; var batteryFullyCharged = false
    var top: [ProcInfo] = []
    var procSnap = ProcSnapshot()
    var memFraction: Double { memTotalGB > 0 ? memUsedGB / memTotalGB : 0 }
    var diskUsedFraction: Double { diskTotalGB > 0 ? 1 - diskFreeGB / diskTotalGB : 0 }

    /// 健康分 + 一句话状态
    var health: (score: Int, status: String) {
        var pen = 0; var why: [(Int, String)] = []
        func add(_ p: Int, _ s: String) { pen += p; why.append((p, s)) }
        if cpu > 85 { add(15, "CPU 占用很高") } else if cpu > 60 { add(6, "CPU 有点忙") }
        if memPressure >= 4 { add(25, "内存非常紧张") } else if memPressure >= 2 { add(12, "内存压力偏高") }
        if swapUsedGB > 4 { add(6, "交换内存用得较多") }
        if let t = cpuTemp { if t > 90 { add(15, "CPU 温度过高") } else if t > 78 { add(5, "CPU 温度偏高") } }
        if diskTotalGB > 0 { let f = diskFreeGB / diskTotalGB; if f < 0.08 { add(15, "磁盘快满了") } else if f < 0.15 { add(5, "磁盘空间偏少") } }
        if uptime > 14 * 86400 { add(5, "很久没重启了") }
        let top = why.max { $0.0 < $1.0 }?.1
        return (max(0, 100 - pen), top ?? "一切正常")
    }
}

// MARK: - 读取器（全部使用无需权限的系统接口，不调用命令行）
enum Readers {
    static func sysctlString(_ n: String) -> String {
        var size = 0; guard sysctlbyname(n, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var b = [CChar](repeating: 0, count: size); sysctlbyname(n, &b, &size, nil, 0); return String(cString: b)
    }
    static func sysctlInt(_ n: String) -> Int? {
        var v: Int64 = 0; var size = MemoryLayout<Int64>.size
        guard sysctlbyname(n, &v, &size, nil, 0) == 0 else { return nil }
        return size == 4 ? Int(Int32(truncatingIfNeeded: v)) : Int(v)
    }
    static func staticInfo(into s: inout Snapshot) {
        s.chip = sysctlString("machdep.cpu.brand_string").replacingOccurrences(of: "Apple ", with: "")
        s.ramGB = Int((sysctlInt("hw.memsize") ?? 0) / 1_073_741_824)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        s.osVersion = "macOS \(v.majorVersion)" + (v.minorVersion > 0 ? ".\(v.minorVersion)" : "")
        s.pCores = sysctlInt("hw.perflevel0.physicalcpu") ?? (sysctlInt("hw.physicalcpu") ?? 0)
        s.eCores = sysctlInt("hw.perflevel1.physicalcpu") ?? 0
        s.gpuCores = gpuInfo().cores ?? 0
    }
    static func uptime() -> TimeInterval {
        var tv = timeval(); var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return ProcessInfo.processInfo.systemUptime }
        return Date().timeIntervalSince1970 - Double(tv.tv_sec)
    }

    // CPU：host_processor_info 差值（零堆分配热路径）
    private nonisolated(unsafe) static var prevTicks: [UInt32] = []
    static func cpuUsage() -> Double {
        var count: mach_msg_type_number_t = 0; var info: processor_info_array_t?; var n: natural_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) == KERN_SUCCESS, let info else { return 0 }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(count) * MemoryLayout<integer_t>.stride)) }
        let totalCount = Int(count)
        if prevTicks.count != totalCount {
            prevTicks = [UInt32](repeating: 0, count: totalCount)
            for i in 0..<totalCount { prevTicks[i] = UInt32(bitPattern: info[i]) }
            return 0
        }
        var busy: UInt64 = 0, total: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        let iUser = Int(CPU_STATE_USER), iSys = Int(CPU_STATE_SYSTEM), iIdle = Int(CPU_STATE_IDLE), iNice = Int(CPU_STATE_NICE)
        for c in 0..<Int(n) {
            let b = c * stride
            let u = UInt32(bitPattern: info[b + iUser])
            let s = UInt32(bitPattern: info[b + iSys])
            let id = UInt32(bitPattern: info[b + iIdle])
            let ni = UInt32(bitPattern: info[b + iNice])
            let du = UInt64(u &- prevTicks[b + iUser])
            let ds = UInt64(s &- prevTicks[b + iSys])
            let did = UInt64(id &- prevTicks[b + iIdle])
            let dni = UInt64(ni &- prevTicks[b + iNice])
            prevTicks[b + iUser] = u; prevTicks[b + iSys] = s; prevTicks[b + iIdle] = id; prevTicks[b + iNice] = ni
            busy &+= du &+ ds &+ dni
            total &+= du &+ ds &+ did &+ dni
        }
        return total > 0 ? min(100, Double(busy) / Double(total) * 100) : 0
    }
    static func loadAvg() -> [Double] { var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); return l }

    // 内存（缓存不可变物理内存总量与页大小）
    private static let totalMemoryBytes: Double = Double(sysctlInt("hw.memsize") ?? 0)
    private static let pageSizeBytes: Double = Double(getpagesize())
    static func memory(into s: inout Snapshot) {
        var st = vm_statistics64(); var cnt = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &st) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(cnt)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &cnt) } }
        s.memTotalGB = totalMemoryBytes / 1_073_741_824
        if r == KERN_SUCCESS {
            let app = Double(st.internal_page_count) - Double(st.purgeable_count)
            s.memUsedGB = (app + Double(st.wire_count) + Double(st.compressor_page_count)) * pageSizeBytes / 1_073_741_824
        }
        s.memPressure = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        var sw = xsw_usage(); var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &size, nil, 0) == 0 { s.swapUsedGB = Double(sw.xsu_used) / 1_073_741_824 }
    }
    /// 直接通过 Mach VM 统计计算可用内存占比（0~100），替代 /usr/bin/memory_pressure 子进程
    static func memoryFreePercent() -> Int {
        var st = vm_statistics64(); var cnt = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &st) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(cnt)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &cnt) } }
        guard r == KERN_SUCCESS, totalMemoryBytes > 0 else { return 50 }
        let totalPages = totalMemoryBytes / pageSizeBytes
        let usedPages = max(0, Double(st.internal_page_count) - Double(st.purgeable_count)) + Double(st.wire_count) + Double(st.compressor_page_count)
        let freePct = Int(((totalPages - usedPages) / totalPages * 100).rounded())
        return max(0, min(100, freePct))
    }

    // 磁盘
    static func disk(into s: inout Snapshot) {
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        s.diskTotalGB = Double(v?.volumeTotalCapacity ?? 0) / 1e9
        s.diskFreeGB = Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1e9
    }

    // 网络（复用单例 SCDynamicStore，避免每次采样新建 configd Mach 端口）
    private nonisolated(unsafe) static var prevNet: (UInt64, UInt64, Date, String)?
    private nonisolated(unsafe) static var ifaceNames: [String: String] = [:]
    private nonisolated(unsafe) static let netStore: SCDynamicStore? = SCDynamicStoreCreate(nil, "MacOptimizer" as CFString, nil, nil)
    static func network(into s: inout Snapshot) {
        let g = netStore.flatMap { SCDynamicStoreCopyValue($0, "State:/Network/Global/IPv4" as CFString) } as? [String: Any]
        let primary = g?["PrimaryInterface"] as? String ?? ""
        s.netIface = primary
        if ifaceNames.isEmpty, let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for i in all { if let b = SCNetworkInterfaceGetBSDName(i) as String?, let n = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? { ifaceNames[b] = n } }
        }
        s.netKind = primary.isEmpty ? "未连接" : (primary.hasPrefix("utun") ? "VPN 隧道" : (ifaceNames[primary] ?? primary))
        if let px = SCDynamicStoreCopyProxies(netStore) as? [String: Any] {
            func on(_ k: String) -> Bool { (px[k] as? Int ?? 0) == 1 }
            var m: [String] = []
            if on("SOCKSEnable") { m.append("SOCKS") }
            if on("HTTPEnable") || on("HTTPSEnable") { m.append("HTTP") }
            if on("ProxyAutoConfigEnable") { m.append("PAC") }
            s.proxy = m.isEmpty ? (primary.hasPrefix("utun") ? "VPN" : "直连") : m.joined(separator: "+")
        }
        var ib: UInt64 = 0, ob: UInt64 = 0
        var ifa: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifa) == 0 {
            var p = ifa
            while let c = p {
                let n = String(cString: c.pointee.ifa_name)
                if c.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), n == primary, let d = c.pointee.ifa_data {
                    let data = d.assumingMemoryBound(to: if_data.self).pointee
                    ib += UInt64(data.ifi_ibytes); ob += UInt64(data.ifi_obytes)
                }
                p = c.pointee.ifa_next
            }
            freeifaddrs(ifa)
        }
        let now = Date()
        if let (pi, po, pt, pn) = prevNet, pn == primary {
            let dt = max(0.2, now.timeIntervalSince(pt))
            func delta(_ a: UInt64, _ b: UInt64) -> Double { Double(a >= b ? a - b : a + (1 << 32) - b) }
            s.downBps = delta(ib, pi) / dt; s.upBps = delta(ob, po) / dt
        }
        prevNet = (ib, ob, now, primary)
    }

    // GPU：IOAccelerator 的 PerformanceStatistics
    static func gpuInfo() -> (util: Double?, cores: Int?) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return (nil, nil) }
        defer { IOObjectRelease(it) }
        var util: Double?, cores: Int?
        var o = IOIteratorNext(it)
        while o != 0 {
            if let st = IORegistryEntryCreateCFProperty(o, "PerformanceStatistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
               let u = st["Device Utilization %"] as? NSNumber { util = u.doubleValue }
            if let c = IORegistryEntryCreateCFProperty(o, "gpu-core-count" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber { cores = c.intValue }
            IOObjectRelease(o); o = IOIteratorNext(it)
        }
        return (util, cores)
    }

    private nonisolated(unsafe) static var previousBatteryAC: Bool?
    private nonisolated(unsafe) static var powerTransitionUntil = Date.distantPast
    // 电池
    static func battery(into s: inout Snapshot) {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else {
            s.battery = nil; s.batteryHealth = nil; s.cycles = nil; s.timeRemaining = nil
            s.batteryTemp = nil; s.batteryTempSource = ""; s.batteryCondition = ""
            s.designMah = 0; s.fullMah = 0; s.nominalMah = 0; s.lowPowerMode = nil
            s.batteryVoltageV = nil; s.batteryCurrentA = nil
            s.batteryInputWatts = nil; s.batteryAdapterWatts = nil; s.batteryPowerUpdated = nil
            s.batteryInputSource = ""; s.batteryFullyCharged = false; s.onAC = false; s.charging = false
            return
        }
        defer { IOObjectRelease(svc) }
        var raw: Unmanaged<CFMutableDictionary>?
        IORegistryEntryCreateCFProperties(svc, &raw, nil, 0)
        let properties = raw?.takeRetainedValue() as? [String: Any] ?? [:]
        func prop(_ k: String) -> Any? { properties[k] }
        s.battery = ((prop("CurrentCapacity") as? NSNumber)?.intValue).flatMap { (0...100).contains($0) ? $0 : nil }
        s.charging = (prop("IsCharging") as? NSNumber)?.boolValue ?? false
        s.onAC = (prop("ExternalConnected") as? NSNumber)?.boolValue ?? false
        s.cycles = (prop("CycleCount") as? NSNumber)?.intValue
        let bd = prop("BatteryData") as? [String: Any]
        let design = (prop("DesignCapacity") as? NSNumber)?.doubleValue ?? (bd?["DesignCapacity"] as? NSNumber)?.doubleValue ?? 0
        let rawMax = (prop("AppleRawMaxCapacity") as? NSNumber)?.doubleValue ?? 0
        let nominal = (prop("NominalChargeCapacity") as? NSNumber)?.doubleValue ?? (bd?["NominalChargeCapacity"] as? NSNumber)?.doubleValue ?? 0
        let full = rawMax > 0 ? rawMax : nominal
        s.designMah = design > 0 ? Int(design) : 0; s.fullMah = full > 0 ? Int(full) : 0; s.nominalMah = nominal > 0 ? Int(nominal) : 0
        let smartTemp = (prop("Temperature") as? NSNumber).map { $0.doubleValue / 100 }.flatMap { (0...80).contains($0) ? $0 : nil }
        let hidTemp = smartTemp == nil ? HIDTemp.batteryTemp() : nil
        s.batteryTemp = smartTemp ?? hidTemp
        s.batteryTempSource = smartTemp != nil ? "电池控制器" : (hidTemp != nil ? "HID 传感器" : "")
        s.batteryCondition = "未取得健康状态"
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list { if let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any], let h = d[kIOPSBatteryHealthKey] as? String {
                s.batteryCondition = h == "Good" ? "正常" : (h == "Fair" ? "一般" : (h == "Poor" ? "建议维修" : h)) } }
        }
        s.batteryHealth = design > 0 && full > 0 ? min(100, Int((full / design * 100).rounded())) : nil
        let t = (prop("TimeRemaining") as? NSNumber)?.intValue ?? 65535
        s.timeRemaining = t > 0 && t < 6000 ? t : nil
        let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
        PowerTelemetry.apply(properties, adapter: adapter, to: &s)
        if let previous = previousBatteryAC, previous != s.onAC { powerTransitionUntil = Date().addingTimeInterval(3) }
        previousBatteryAC = s.onAC
        if s.onAC && Date() < powerTransitionUntil { s.batteryInputWatts = nil; s.batteryInputSource = "电源切换中，等待遥测更新" }
        if s.onAC && s.batteryAdapterWatts == nil { s.batteryAdapterWatts = Readers.adapterWatts() }
        s.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    // 适配器额定功率：只读 AppleACPIACAdapter 的 AdapterDetails，读不到就返回 nil（不可读），
    // 绝不拿充电器输入功率或电池电压电流反推额定功率。
    static func adapterWatts() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleACPIACAdapter"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var o = IOIteratorNext(it)
        while o != 0 {
            defer { IOObjectRelease(o); o = IOIteratorNext(it) }
            if let d = IORegistryEntryCreateCFProperty(o, "AdapterDetails" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any] {
                for k in ["Watts", "AdapterWatts", "Power"] {
                    if let v = d[k] as? NSNumber, v.doubleValue > 0 { return v.doubleValue }
                }
            }
            if let v = IORegistryEntryCreateCFProperty(o, "Watts" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber, v.doubleValue > 0 { return v.doubleValue }
        }
        return nil
    }

    // 外接设备电量：只匹配 HID / 蓝牙设备类（~30 节点），不再递归扫描整棵 3000+ 节点 IORegistry
    static func devices() -> [DeviceBattery] {
        var out: [DeviceBattery] = []
        var seen = Set<String>()
        let parentFlags = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        for serviceClass in ["IOHIDDevice", "IOHIDEventService"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(serviceClass), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                guard let percent = IORegistryEntryCreateCFProperty(entry, "BatteryPercent" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber,
                      (0...100).contains(percent.intValue) else { continue }
                guard let name = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, "Product" as CFString, nil, parentFlags) as? String, !name.isEmpty else { continue }
                if seen.insert(name).inserted {
                    out.append(DeviceBattery(name: name, percent: percent.intValue, kind: BTKind.symbol(name, minor: "")))
                }
            }
        }
        return out
    }

    // 进程：单次 PROC_PIDTASKALLINFO 系统调用同时取 CPU/RSS 与启动时间/进程名，syscall 减半
    private nonisolated(unsafe) static var prevProc: [Int32: UInt64] = [:]
    private nonisolated(unsafe) static var prevProcTime: UInt64 = 0
    private static let lastProcCPUBox = LockedBox<[Int32: Double]>([:])
    /// 供一键体检直接复用的最近一次进程 CPU 占比快照（零子进程）
    static func cachedProcCPU() -> [Int32: Double] { lastProcCPUBox.value }
    /// 进程元信息缓存带启动时间：进程号被系统复用时重新解析名称、路径与归属
    private nonisolated(unsafe) static var procMeta: [Int32: (start: Date?, name: String, path: String, owner: ProcOwner)] = [:]
    private static let growthTracker = ProcGrowthTracker()
    private static let timebase: Double = { var t = mach_timebase_info(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) }()

    static func sampleProcesses(appNames: [String: String] = [:], appPids: [String: Int32] = [:], at nowDate: Date = Date(), topLimit: Int = 8) -> (top: [ProcInfo], snap: ProcSnapshot) {
        let n = proc_listallpids(nil, 0); guard n > 0 else { return ([], growthTracker.record(samples: [], at: nowDate)) }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        let now = mach_absolute_time()
        let dtNs = prevProcTime > 0 ? Double(now - prevProcTime) * timebase : 0
        let expectedSize = Int32(MemoryLayout<proc_taskallinfo>.size)
        var cur: [Int32: UInt64] = [:]
        var cpuMap: [Int32: Double] = [:]
        var raws: [RawProcSample] = []
        let cap = Int(max(0, got))
        cur.reserveCapacity(cap)
        cpuMap.reserveCapacity(cap)
        raws.reserveCapacity(cap)

        for pid in pids.prefix(cap) where pid > 0 {
            var all = proc_taskallinfo()
            let r = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, expectedSize)
            guard r == expectedSize else { continue }
            let ti = all.ptinfo
            let t = ti.pti_total_user + ti.pti_total_system
            cur[pid] = t
            let start: Date? = all.pbsd.pbi_start_tvsec > 0
                ? Date(timeIntervalSince1970: Double(all.pbsd.pbi_start_tvsec) + Double(all.pbsd.pbi_start_tvusec) / 1_000_000)
                : nil
            let cpu: Double
            if dtNs > 0, procMeta[pid]?.start == start, let p = prevProc[pid], t >= p {
                cpu = Double(t - p) * timebase / dtNs * 100
            } else {
                cpu = 0
            }
            cpuMap[pid] = cpu
            let memMB = Double(ti.pti_resident_size) / 1_048_576
            let meta: (start: Date?, name: String, path: String, owner: ProcOwner)
            if let cached = procMeta[pid], cached.start == start {
                meta = cached
            } else {
                var name = withUnsafeBytes(of: all.pbsd.pbi_name) { raw -> String in
                    let bytes = raw.prefix { $0 != 0 }
                    return String(decoding: bytes, as: UTF8.self)
                }
                if name.isEmpty {
                    var nameBuf = [CChar](repeating: 0, count: 256)
                    proc_name(pid, &nameBuf, 256)
                    name = String(cString: nameBuf)
                }
                let path = PidPath.path(pid, refresh: true)
                let owner = path.isEmpty
                    ? ProcOwner(name: name.isEmpty ? "pid \(pid)" : name, bundlePath: nil, kind: .system)
                    : ProcDescribe.owner(path: path, appNames: appNames)
                if owner.kind == .app, let bp = owner.bundlePath, let appName = appNames[bp], !appName.isEmpty {
                    name = appName
                } else if name.isEmpty {
                    name = owner.name.isEmpty ? "pid \(pid)" : owner.name
                }
                meta = (start, name, path, owner)
                procMeta[pid] = meta
            }
            let mainPid = meta.owner.bundlePath.flatMap { appPids[$0] }
            raws.append(RawProcSample(pid: pid, startTime: start, name: meta.name, path: meta.path, owner: meta.owner, cpu: cpu, memMB: memMB, mainAppPid: mainPid))
        }
        if procMeta.count > 600 { procMeta = procMeta.filter { cur[$0.key] != nil } }
        prevProc = cur; prevProcTime = now
        lastProcCPUBox.value = cpuMap

        let snap = growthTracker.record(samples: raws, at: nowDate)
        let top = dtNs > 0
            ? snap.processes.sorted { $0.cpu > $1.cpu }.prefix(topLimit).map(\.procInfo)
            : []
        return (Array(top), snap)
    }

    static func topProcesses(limit: Int = 5) -> [ProcInfo] {
        sampleProcesses(topLimit: limit).top
    }

    // 自身资源占用
    static func selfUsage() -> (cpuSeconds: Double, rssMB: Double) {
        var ti = proc_taskinfo()
        _ = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size))
        return (Double(ti.pti_total_user + ti.pti_total_system) * timebase / 1e9, Double(ti.pti_resident_size) / 1_048_576)
    }
}

// MARK: - SMC（只读：温度和风扇转速；不需要管理员权限）
final class SMC: @unchecked Sendable {
    struct KI { var size: UInt32 = 0; var type: UInt32 = 0; var attr: UInt8 = 0; var p1: UInt8 = 0; var p2: UInt8 = 0; var p3: UInt8 = 0 }
    struct KeyData {
        var key: UInt32 = 0
        var vers = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt16(0))
        var plimit = (UInt16(0), UInt16(0), UInt32(0), UInt32(0), UInt32(0))
        var info = KI(); var result: UInt8 = 0; var status: UInt8 = 0; var data8: UInt8 = 0; var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }
    static let shared = SMC()
    private var conn: io_connect_t = 0
    private let keyInfoLock = NSLock()
    private var keyInfoCache: [UInt32: (size: UInt32, type: UInt32)] = [:]
    private(set) var cpuKeys: [String] = []; private(set) var gpuKeys: [String] = []
    private var enumerated = false
    init() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        if svc != 0 { _ = IOServiceOpen(svc, mach_task_self_, 0, &conn); IOObjectRelease(svc) }
    }
    var available: Bool { conn != 0 }
    static func fourcc(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    static func str(_ v: UInt32) -> String { String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xff) }, encoding: .ascii) ?? "" }
    private func call(_ i: inout KeyData) -> Bool {
        var o = KeyData(); var sz = MemoryLayout<KeyData>.stride
        let r = IOConnectCallStructMethod(conn, 2, &i, MemoryLayout<KeyData>.stride, &o, &sz)
        i = o; return r == KERN_SUCCESS && o.result == 0
    }
    func read(_ k: String) -> (type: String, bytes: [UInt8])? {
        guard conn != 0 else { return nil }
        let code = SMC.fourcc(k)
        let cached: (size: UInt32, type: UInt32)? = keyInfoLock.withLock { keyInfoCache[code] }
        let size: UInt32
        let type: UInt32
        if let c = cached {
            size = c.size; type = c.type
        } else {
            var i = KeyData(); i.key = code; i.data8 = 9
            guard call(&i) else { return nil }
            size = i.info.size; type = i.info.type
            keyInfoLock.withLock { keyInfoCache[code] = (size, type) }
        }
        var j = KeyData(); j.key = code; j.info.size = size; j.data8 = 5
        guard call(&j), size <= 32 else { return nil }
        var b = j.bytes
        return (SMC.str(type), withUnsafeBytes(of: &b) { Array($0.prefix(Int(size))) })
    }
    func number(_ k: String) -> Double? {
        guard let (t, b) = read(k) else { return nil }
        switch t {
        case "flt " where b.count == 4: return Double(b.withUnsafeBytes { $0.load(as: Float.self) })
        case "ui8 ": return b.first.map(Double.init)
        case "ui16" where b.count == 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case "fpe2" where b.count == 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4
        case "sp78" where b.count == 2: return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256
        default: return nil
        }
    }
    /// 一次性枚举温度键（启动后在后台做一次）
    func enumerate() {
        guard !enumerated, conn != 0 else { return }; enumerated = true
        guard let c = read("#KEY")?.bytes else { return }
        let n = c.reduce(0) { $0 << 8 | Int($1) }
        for idx in 0..<min(n, 4000) {
            var i = KeyData(); i.data8 = 8; i.data32 = UInt32(idx)
            guard call(&i) else { continue }
            let k = SMC.str(i.key)
            if k.hasPrefix("Tp") || k.hasPrefix("Te") || k.hasPrefix("TC") { cpuKeys.append(k) }
            else if k.hasPrefix("Tg") || k.hasPrefix("TG") { gpuKeys.append(k) }
        }
        // 只保留能读出合理数值的键，并限制数量，降低每次采样的调用次数
        cpuKeys = Array(cpuKeys.filter { (number($0) ?? 0) > 15 }.prefix(16))
        gpuKeys = Array(gpuKeys.filter { (number($0) ?? 0) > 15 }.prefix(8))
    }
    func avgTemp(_ keys: [String]) -> Double? {
        let v = keys.compactMap { number($0) }.filter { $0 > 15 && $0 < 130 }
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
    func fans() -> (rpm: [Double], min: Double, max: Double)? {
        guard let n = number("FNum"), n > 0 else { return nil }
        let rpm = (0..<Int(n)).map { number("F\($0)Ac") ?? 0 }
        return (rpm, number("F0Mn") ?? 0, number("F0Mx") ?? 0)
    }
}

// MARK: - HID 温度（SMC 不可用时的后备，使用公开 dylib 中的 IOHIDEventSystemClient）
enum HIDTemp {
    typealias CreateF = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatchF = @convention(c) (AnyObject, CFDictionary) -> Int32
    typealias CopySvcF = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias CopyPropF = @convention(c) (AnyObject, CFString) -> Unmanaged<CFTypeRef>?
    typealias CopyEvF = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias GetFloatF = @convention(c) (AnyObject, Int32) -> Double
    private nonisolated(unsafe) static let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    private static func sym<T>(_ n: String) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
    private nonisolated(unsafe) static var services: [AnyObject]? = {
        guard let create: CreateF = sym("IOHIDEventSystemClientCreate"), let setm: SetMatchF = sym("IOHIDEventSystemClientSetMatching"),
              let copys: CopySvcF = sym("IOHIDEventSystemClientCopyServices"), let c = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        _ = setm(c, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        client = c
        return copys(c)?.takeRetainedValue() as? [AnyObject]
    }()
    private nonisolated(unsafe) static var client: AnyObject?
    static func cpuDie() -> Double? { read { $0.contains("tdie") }.max() }
    static func batteryTemp() -> Double? { let v = read { $0.contains("gas gauge battery") }; return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
    static func read(_ match: (String) -> Bool) -> [Double] {
        guard let svcs = services, let prop: CopyPropF = sym("IOHIDServiceClientCopyProperty"), let ev: CopyEvF = sym("IOHIDServiceClientCopyEvent"), let gf: GetFloatF = sym("IOHIDEventGetFloatValue") else { return [] }
        var v: [Double] = []
        for s in svcs {
            guard let n = prop(s, "Product" as CFString)?.takeRetainedValue() as? String, match(n) else { continue }
            if let e = ev(s, 15, 0, 0)?.takeRetainedValue() { let t = gf(e, 15 << 16); if t > 5 && t < 130 { v.append(t) } }
        }
        return v
    }
}

// MARK: - 采样调度
@MainActor
final class Monitor: ObservableObject {
    static let shared = Monitor()
    @Published private(set) var s = Snapshot()
    @Published private(set) var cpuHist: [Double] = []
    @Published private(set) var gpuHist: [Double] = []
    @Published private(set) var upHist: [Double] = []
    @Published private(set) var downHist: [Double] = []
    @Published private(set) var interval: TimeInterval = 0
    static let detailInterval: TimeInterval = 2, lightInterval: TimeInterval = 5
    let histLen = 40
    var panelOpen = false { didSet { reschedule() } }
    var resourcesShown = false { didSet { reschedule() } }
    var dashboardShown = false { didSet { reschedule() } }
    var mainWindowVisible: () -> Bool = { true }
    var menuBarEnabled = true { didSet { reschedule() } }
    var alertsEnabled = false { didSet { reschedule() } }
    var detail: Bool { panelOpen || ((dashboardShown || resourcesShown) && mainWindowVisible()) }
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "monitor", qos: .utility)
    private let tickBox = LockedBox(0)
    private var started = false

    func start() {
        guard !started else { return }; started = true
        q.async {
            var x = Snapshot(); Readers.staticInfo(into: &x)
            _ = Readers.cpuUsage(); SMC.shared.enumerate()
            let staticSnap = x
            onMainActor { var y = self.s; y.chip = staticSnap.chip; y.ramGB = staticSnap.ramGB; y.osVersion = staticSnap.osVersion; y.pCores = staticSnap.pCores; y.eCores = staticSnap.eCores; y.gpuCores = staticSnap.gpuCores; self.s = y; self.reschedule() }
        }
    }
    /// 根据可见状态调整频率：面板/仪表盘可见 2 秒；只有菜单栏 5 秒；什么都不显示时停止
    func reschedule() {
        guard started else { return }
        let want: TimeInterval = detail ? Monitor.detailInterval : ((menuBarEnabled || alertsEnabled) ? Monitor.lightInterval : 0)
        if want == interval, timer != nil || want == 0 { return }
        timer?.cancel(); timer = nil; interval = want
        guard want > 0 else { return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: want, leeway: .milliseconds(Int(want * 200)))
        t.setEventHandler { [weak self] in onMainActor { self?.sample() } }
        timer = t; t.resume()
    }
    func sampleNow(full: Bool = true) { sample(forceFull: full) }

    private func sample(forceFull: Bool = false) {
        // 输入在主线程快照后再回 q 采样：两端都是 async，任何一端卡住都不会死锁
        let full = forceFull || detail
        let wantNet = !full && BatteryAlerts.shared.settings.menuIndicator == "net"
        let prev = s
        let alerts = alertsEnabled
        let tb = tickBox
        var appNames: [String: String] = [:]
        var appPids: [String: Int32] = [:]
        if full {
            for a in NSWorkspace.shared.runningApplications {
                if let p = a.bundleURL?.path {
                    if let ln = a.localizedName { appNames[p] = ln }
                    appPids[p] = a.processIdentifier
                }
            }
        }
        let namesSnap = appNames, pidsSnap = appPids
        q.async { [weak self] in Self.sampleBody(full: full, wantNet: wantNet, prev: prev, alerts: alerts, appNames: namesSnap, appPids: pidsSnap, tickBox: tb, target: self) }
    }
    nonisolated private static func sampleBody(full: Bool, wantNet: Bool, prev: Snapshot, alerts: Bool, appNames: [String: String], appPids: [String: Int32], tickBox: LockedBox<Int>, target: Monitor?) {
        var x = prev
        x.cpu = Readers.cpuUsage()
        x.uptime = Readers.uptime()
        Readers.memory(into: &x)
        x.load = Readers.loadAvg()
        let tick = tickBox.withLock { $0 += 1; return $0 }
        if full {
            let smc = SMC.shared
            if tick % 3 == 1 {   // 温度、风扇变化慢，每 3 次采样读一次 SMC
                x.cpuTemp = smc.avgTemp(smc.cpuKeys) ?? HIDTemp.cpuDie()
                x.gpuTemp = smc.avgTemp(smc.gpuKeys)
                if let f = smc.fans() { x.fans = f.rpm; x.fanMin = f.min; x.fanMax = f.max } else { x.fans = nil }
            }
            let g = Readers.gpuInfo(); x.gpu = g.util
            Readers.network(into: &x)
            let procRes = Readers.sampleProcesses(appNames: appNames, appPids: appPids)
            x.top = procRes.top
            x.procSnap = procRes.snap
            if tick % 5 == 1 { Readers.disk(into: &x); Readers.battery(into: &x); x.devices = Readers.devices() }
        } else if x.diskTotalGB == 0 { Readers.disk(into: &x) }
        if wantNet { Readers.network(into: &x) }
        if !full && alerts && tick % 6 == 1 { Readers.disk(into: &x); Readers.battery(into: &x) }
        // 2.8 功率趋势：后台每 30 秒读一次电池（只读 IORegistry 一个对象，开销很小）；前台沿用每 10 秒
        else if !full && tick % 6 == 1 { Readers.battery(into: &x) }
        let snap = x
        let full2 = full
        onMainActor {
            guard let target else { return }
            target.s = snap
            func push(_ a: inout [Double], _ v: Double) { a.append(v); if a.count > target.histLen { a.removeFirst(a.count - target.histLen) } }
            push(&target.cpuHist, snap.cpu)
            if full2 { push(&target.gpuHist, snap.gpu ?? 0); push(&target.upHist, snap.upBps); push(&target.downHist, snap.downBps) }
            PowerHistory.shared.record(snap)
            target.onSample?(snap)
        }
    }
    var onSample: ((Snapshot) -> Void)?
    /// 测试用：直接注入数据
    #if MO_TESTS
    func inject(_ x: Snapshot, cpu: [Double], gpu: [Double], up: [Double], down: [Double]) { s = x; cpuHist = cpu; gpuHist = gpu; upHist = up; downHist = down }
    #endif
}

// MARK: - 常亮 / 麦克风 / 截图
enum PowerAssertions {
    /// 查询系统当前是否记录了本进程满足条件的电源断言（KeepAwake 与 DockMode 共用）。
    static func hasCurrentProcessAssertion(matching: ([String: Any]) -> Bool) -> Bool {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess,
              let d = dict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return (d[NSNumber(value: getpid())] ?? []).contains(where: matching)
    }
}

@MainActor
final class KeepAwake: ObservableObject {
    static var shared = KeepAwake()
    static let key = "keepAwake.enabled"
    static let pauseOnBatteryKey = "keepAwake.pauseOnBattery"
    @Published private(set) var on = false
    @Published private(set) var pausedOnBattery = false
    @Published var pauseOnBattery: Bool {
        didSet {
            defaults.set(pauseOnBattery, forKey: Self.pauseOnBatteryKey)
            if !pauseOnBattery && pausedOnBattery && savedOn {
                pausedOnBattery = false
                startAssertion()
            } else if pauseOnBattery && on && !readPower() {
                pauseForBattery()
            }
        }
    }
    var readPower: @MainActor () -> Bool = DockMode.systemOnAC
    private var id: IOPMAssertionID = 0
    private var lastOnAC: Bool? = nil
    var defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.pauseOnBatteryKey) == nil {
            self.pauseOnBattery = true
        } else {
            self.pauseOnBattery = defaults.bool(forKey: Self.pauseOnBatteryKey)
        }
    }
    /// 用户点按钮：切换并保存，下次启动（含 --background）按保存的状态恢复
    func toggle() {
        if on || pausedOnBattery {
            stop()
            pausedOnBattery = false
            defaults.set(false, forKey: Self.key)
        } else {
            defaults.set(true, forKey: Self.key)
            pausedOnBattery = false
            startAssertion()
            lastOnAC = readPower()
        }
    }
    var savedOn: Bool { defaults.bool(forKey: Self.key) }
    /// 启动时恢复；退出时 stop() 只释放断言，不改保存的状态
    func restore() {
        let onAC = readPower()
        lastOnAC = onAC
        guard savedOn else { return }
        if pauseOnBattery && !onAC {
            pausedOnBattery = true
        } else {
            pausedOnBattery = false
            startAssertion()
        }
    }
    /// 电源状态变化（由采样周期回调）：拔电自动暂停常亮，重新插电自动恢复
    func handlePower(onAC: Bool) {
        defer { lastOnAC = onAC }
        guard pauseOnBattery else {
            if pausedOnBattery && savedOn {
                pausedOnBattery = false
                startAssertion()
            }
            return
        }
        if !onAC {
            // 仅在 AC→电池 切换时自动暂停；若用户拔电后手动点击开启，允许本次临时常亮
            if on && (lastOnAC ?? true) {
                pauseForBattery()
            }
        } else {
            if pausedOnBattery && savedOn {
                pausedOnBattery = false
                startAssertion()
            }
        }
    }
    private func pauseForBattery() {
        stop()
        pausedOnBattery = true
    }
    func startAssertion() {
        guard !on else { return }
        if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Mac一键优化：保持常亮" as CFString, &id) == kIOReturnSuccess { on = true }
    }
    func stop() { if on { IOPMAssertionRelease(id); on = false } }
    /// 系统里本进程是否持有常亮断言（测试用）
    static func systemSeesAssertion() -> Bool {
        PowerAssertions.hasCurrentProcessAssertion {
            ($0["AssertType"] as? String) == (kIOPMAssertionTypePreventUserIdleDisplaySleep as String)
                || ($0["AssertName"] as? String)?.contains("保持常亮") == true
        }
    }
}

enum Mic {
    static func defaultInput() -> AudioDeviceID? {
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }
    private static var muteAddr: AudioObjectPropertyAddress { AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain) }
    static var available: Bool {
        guard let d = defaultInput() else { return false }
        var addr = muteAddr
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(d, &addr) && AudioObjectIsPropertySettable(d, &addr, &settable) == noErr && settable.boolValue
    }
    static var muted: Bool {
        guard let d = defaultInput() else { return false }
        var addr = muteAddr
        var v: UInt32 = 0; var size = UInt32(4)
        return AudioObjectGetPropertyData(d, &addr, 0, nil, &size, &v) == noErr && v == 1
    }
    @discardableResult static func setMuted(_ m: Bool) -> Bool {
        guard let d = defaultInput() else { return false }
        var addr = muteAddr
        var v: UInt32 = m ? 1 : 0
        return AudioObjectSetPropertyData(d, &addr, 0, nil, 4, &v) == noErr
    }
}

// MARK: - 累计清理统计（持久化）
@MainActor
final class CleanStats: ObservableObject {
    static var shared = CleanStats(defaults: .standard)
    let d: UserDefaults
    @Published private(set) var optimized: Int
    @Published private(set) var quitApps: Int
    @Published private(set) var freedMB: Double
    init(defaults: UserDefaults) {
        d = defaults
        optimized = d.integer(forKey: "stats.optimized"); quitApps = d.integer(forKey: "stats.quitApps"); freedMB = d.double(forKey: "stats.freedMB")
    }
    func addOptimized(_ n: Int) { onMainActor { self.optimized += n; self.d.set(self.optimized, forKey: "stats.optimized") } }
    func addQuit(memMB: Double) {
        onMainActor {
            self.quitApps += 1; self.freedMB += max(0, memMB)
            self.d.set(self.quitApps, forKey: "stats.quitApps"); self.d.set(self.freedMB, forKey: "stats.freedMB")
        }
    }
}
