// 2.4 网络：Wi-Fi 状态、连通性检测与系统 networkQuality 测速（从 Records/V24.swift 拆出）。
import AppKit
import CoreWLAN
import Foundation

// MARK: - 网络卡片数据：Wi-Fi（CoreWLAN）、公网 IP、ChatGPT
struct WiFiState: Equatable { var connected: Bool; var ssid: String?; var rssi: Int?; var noise: Int?; var txRate: Double?; var channel: Int?; var band: String?; var iface: String? }
enum WiFiRead {
    static func system() -> WiFiState {
        guard let i = CWWiFiClient.shared().interface() else { return WiFiState(connected: false) }
        let rssi = i.rssiValue(), tx = i.transmitRate()
        guard i.powerOn(), rssi != 0 else { return WiFiState(connected: false, iface: i.interfaceName) }
        var band: String?
        if let ch = i.wlanChannel() {
            switch ch.channelBand { case .band2GHz: band = "2.4 GHz"; case .band5GHz: band = "5 GHz"; case .band6GHz: band = "6 GHz"; default: band = nil }
        }
        return WiFiState(connected: true, ssid: i.ssid(), rssi: rssi, noise: i.noiseMeasurement() == 0 ? nil : i.noiseMeasurement(), txRate: tx > 0 ? tx : nil, channel: i.wlanChannel()?.channelNumber, band: band, iface: i.interfaceName)
    }
    /// 信号等级只按 RSSI 的通用分段描述，不做排名
    static func signalText(_ rssi: Int?) -> String {
        guard let r = rssi else { return "未知" }
        let q = r >= -55 ? "很好" : (r >= -67 ? "良好" : (r >= -75 ? "一般" : "较弱"))
        return "\(r) dBm（\(q)）"
    }
}
enum Reach: Equatable { case unknown, checking, ok(code: Int, ms: Int), fail(String)
    var text: String {
        switch self {
        case .unknown: return "未检测"; case .checking: return "检测中…"
        case .ok(let c, let ms): return "能连上 · HTTP \(c) · \(ms) ms"
        case .fail(let e): return "连不上 · " + e
        }
    }
    var isOK: Bool { if case .ok = self { return true }; return false }
}
enum ReachClassify {
    /// 服务器回了任何 HTTP 状态（含 403 人机验证）都说明网络能到达；只有超时/连接错误才算连不上
    static func classify(status: Int?, error: Error?, ms: Int) -> Reach {
        if let s = status, s > 0 { return .ok(code: s, ms: ms) }
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return .fail("超时")
            case .cannotFindHost, .dnsLookupFailed: return .fail("域名解析失败")
            case .cannotConnectToHost: return .fail("无法建立连接")
            case .secureConnectionFailed, .serverCertificateUntrusted: return .fail("TLS 握手失败")
            case .notConnectedToInternet: return .fail("没有网络")
            case .networkConnectionLost: return .fail("连接中断")
            default: return .fail("错误 \(e.code.rawValue)")
            }
        }
        return .fail(error.map { ($0 as NSError).localizedDescription } ?? "无响应")
    }
    static func validIP(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var a4 = in_addr(), a6 = in6_addr()
        return inet_pton(AF_INET, t, &a4) == 1 || inet_pton(AF_INET6, t, &a6) == 1
    }
}
@MainActor
final class NetCard: ObservableObject {
    static var shared = NetCard()
    @Published var wifi: WiFiState?
    @Published var publicIP: String?
    @Published var ipNote = "未检测"
    @Published var chatGPT: Reach = .unknown
    @Published var updated: Date?
    @Published var running = false
    var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 8; c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: c)
    }()
    func refreshIfStale() { if MOTests.active { return }; if updated == nil || Date().timeIntervalSince(updated!) > 300 { refresh() } }
    func refresh() {
        guard !running, !MOTests.active else { return }
        running = true; chatGPT = .checking
        DispatchQueue.global(qos: .utility).async {
            let w = WiFiRead.system()
            onMainActor { self.wifi = w }
        }
        let g = DispatchGroup()
        let ipBox = LockedBox<(String?, String)>((nil, "读不到"))
        let urlSession = session
        g.enter()
        Self.fetchIP(session: urlSession, ["https://api.ipify.org", "https://4.ipw.cn"]) { v, src in
            ipBox.value = (v, v == nil ? "读不到（两个查询服务都没有返回）" : "来源 \(src)")
            g.leave()
        }
        let reachBox = LockedBox<Reach>(.unknown)
        g.enter()
        var req = URLRequest(url: URL(string: "https://chatgpt.com/")!, timeoutInterval: 8); req.httpMethod = "HEAD"
        let t0 = Date()
        urlSession.dataTask(with: req) { _, resp, err in
            reachBox.value = ReachClassify.classify(status: (resp as? HTTPURLResponse)?.statusCode, error: err, ms: Int(Date().timeIntervalSince(t0) * 1000))
            g.leave()
        }.resume()
        g.notify(queue: .main) {
            let (ip, note) = ipBox.value
            let reach = reachBox.value
            MainActor.assumeIsolated {
                self.publicIP = ip; self.ipNote = note; self.chatGPT = reach; self.updated = Date(); self.running = false
            }
        }
    }
    nonisolated private static func fetchIP(session: URLSession, _ urls: [String], done: @escaping @Sendable (String?, String) -> Void) {
        guard let u = urls.first, let url = URL(string: u) else { done(nil, ""); return }
        session.dataTask(with: url) { d, _, _ in
            if let d, let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), ReachClassify.validIP(s) { done(s, url.host ?? u) }
            else { Self.fetchIP(session: session, Array(urls.dropFirst()), done: done) }
        }.resume()
    }
}

// MARK: - 测速：调用系统自带 networkQuality（Apple 测速服务器），曲线来自同时段网卡计数器的真实采样
struct NQResult: Equatable {
    var downMbps: Double?; var upMbps: Double?
    var idleMs: Double?; var downMs: Double?; var upMs: Double?
    var jitterMs: Double?; var jitterSamples = 0
    var endpoint = ""; var iface = ""; var error: String?
}
enum NQParse {
    static func median(_ xs: [Double]) -> Double? {
        let s = xs.filter { $0 > 0 && $0.isFinite }.sorted(); guard !s.isEmpty else { return nil }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
    /// 抖动：相邻两次空闲延迟之差的平均值（常见测速页的算法）；少于 2 次为未知
    static func jitter(_ xs: [Double]) -> Double? {
        guard xs.count >= 2 else { return nil }
        return zip(xs.dropFirst(), xs).map { abs($0 - $1) }.reduce(0, +) / Double(xs.count - 1)
    }
    static func nums(_ v: Any?) -> [Double] { (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? [] }
    static func loaded(_ j: [String: Any], _ dir: String) -> Double? {
        // 负载下延迟：优先用测速中实际测到的请求往返样本；没有就用 RPM（每分钟往返次数）换算
        let keys = j.keys.filter { $0.hasPrefix("lud_") && $0.contains("_\(dir)_") && ($0.contains("req_resp") || $0.contains("h2")) }.sorted()
        let xs = keys.flatMap { nums(j[$0]) }
        if let m = median(xs) { return m }
        if let rpm = (j["\(dir)_responsiveness"] as? NSNumber)?.doubleValue, rpm > 0 { return 60_000 / rpm }
        return nil
    }
    static func parse(_ data: Data) -> NQResult {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return NQResult(error: "测速工具没有返回可读结果") }
        var r = NQResult()
        r.endpoint = j["test_endpoint"] as? String ?? ""; r.iface = j["interface_name"] as? String ?? ""
        if let d = (j["dl_throughput"] as? NSNumber)?.doubleValue, d > 0 { r.downMbps = d / 1_000_000 }
        if let u = (j["ul_throughput"] as? NSNumber)?.doubleValue, u > 0 { r.upMbps = u / 1_000_000 }
        let idle = nums(j["il_h2_req_resp"])
        if let b = (j["base_rtt"] as? NSNumber)?.doubleValue, b > 0 { r.idleMs = b } else { r.idleMs = median(idle) }
        r.jitterMs = jitter(idle); r.jitterSamples = idle.count
        r.downMs = loaded(j, "dl"); r.upMs = loaded(j, "ul")
        if let code = j["error_code"] as? NSNumber {
            r.error = "测速没有完成（networkQuality 错误 \(code.intValue)）" + (r.downMbps == nil && r.upMbps == nil ? "，本次没有速度结果" : "，下面只显示已测到的部分")
        } else if r.downMbps == nil && r.upMbps == nil { r.error = "测速没有测出速度" }
        return r
    }
    static func tier(down: Double?, up: Double?) -> String {
        guard let d = down else { return "没有测出下载速度" }
        var s = d < 10 ? "低于 10 Mbps：网页、标清视频可以，高清视频容易卡"
            : d < 50 ? "10–50 Mbps：高清视频、视频会议够用"
            : d < 100 ? "50–100 Mbps：单路 4K 视频够用"
            : d < 300 ? "100–300 Mbps：几台设备同时看高清/4K 比较顺"
            : d < 1000 ? "300 Mbps–1 Gbps：大文件下载快，多台设备同时 4K 也够用"
            : "1 Gbps 以上：带宽很充足，慢通常是对方服务器或 Wi-Fi 链路"
        if let u = up { s += String(format: "；上传 %.0f Mbps", u) + (u >= 50 ? "，视频会议、上传大文件都够用" : (u >= 10 ? "，视频会议够用" : "，上传大文件会慢")) }
        return s
    }
}
@MainActor
final class SpeedTest24: ObservableObject {
    static var shared = SpeedTest24()
    enum Phase: Equatable { case idle, running, done, failed }
    @Published var phase: Phase = .idle
    @Published var down: [Double] = []   // Mbps，每 0.5 秒一点，同时段主网卡入方向实测
    @Published var up: [Double] = []
    @Published var result: NQResult?
    @Published var finished: Date?
    @Published var elapsed = 0.0
    private var proc: Process?
    private var timer: Timer?
    private var cancelled = false
    static let sampleInterval = 0.5, maxRuntime = 25
    func startIfStale() { if MOTests.active { return }; if phase != .running && (finished == nil || Date().timeIntervalSince(finished!) > 600) { start() } }
    func start() {
        guard phase != .running, !MOTests.active else { return }
        cancelled = false
        down = []; up = []; result = nil; elapsed = 0; phase = .running
        let iface = TunDetect.primaryInterface()
        let sampleBox = LockedBox<((UInt64, UInt64)?, Date)>((IfCounters.read()[iface], Date()))
        let t0 = Date()
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            let now = Date(), c = IfCounters.read()[iface]
            let prev = sampleBox.withLock { state -> ((UInt64, UInt64)?, Date) in
                let old = state; state = (c, now); return old
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let a = c, let b = prev.0, let di = IfCounters.delta(a.0, b.0), let du = IfCounters.delta(a.1, b.1) {
                    let s = now.timeIntervalSince(prev.1)
                    self.down.append(Double(di) * 8 / s / 1e6); self.up.append(Double(du) * 8 / s / 1e6)
                }
                self.elapsed = now.timeIntervalSince(t0)
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        p.arguments = ["-s", "-c", "-M", "\(Self.maxRuntime)"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        let bufferBox = LockedBox(Data())
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            bufferBox.withLock { buf in
                let remaining = max(0, ProcessRunner.outputLimit - buf.count)
                if remaining > 0 { buf.append(chunk.prefix(remaining)) }
            }
        }
        p.terminationHandler = { [weak self] _ in
            reader.readabilityHandler = nil
            let tail = reader.readDataToEndOfFile()
            try? reader.close()
            let data = bufferBox.withLock { buf -> Data in
                let remaining = max(0, ProcessRunner.outputLimit - buf.count)
                if remaining > 0, !tail.isEmpty { buf.append(tail.prefix(remaining)) }
                return buf
            }
            let r = NQParse.parse(data)
            Task { @MainActor [weak self] in
                guard let self, !self.cancelled else { return }
                self.finish(r)
            }
        }
        do {
            try p.run()
            try? pipe.fileHandleForWriting.close()
            proc = p
        } catch {
            reader.readabilityHandler = nil
            try? reader.close()
            try? pipe.fileHandleForWriting.close()
            finish(NQResult(error: "无法启动系统测速工具 networkQuality"))
        }
    }
    func finish(_ r: NQResult) {
        timer?.invalidate(); timer = nil; proc = nil
        result = r; finished = Date(); phase = (r.downMbps == nil && r.upMbps == nil) ? .failed : .done
    }
    /// 取消：只结束本应用自己启动的测速子进程，并立即回到空闲态
    func cancel() {
        cancelled = true
        timer?.invalidate(); timer = nil
        if let p = proc {
            proc = nil
            if p.isRunning { p.terminate() }
        }
        if phase == .running { phase = .idle }
    }
    #if MO_TESTS
    func inject(_ r: NQResult?, down: [Double], up: [Double], phase: Phase) { result = r; self.down = down; self.up = up; self.phase = phase; finished = Date() }
    #endif
}

