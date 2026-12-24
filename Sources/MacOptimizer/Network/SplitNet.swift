// 2.29.0：国内直连与海外加速（split-net）集成。
// 复用随应用打包的 split-net 规则与脚本，提供免权限只读状态探测、管理员授权一键应用/卸载，以及用户可编辑的 profile.json 副本。
import SwiftUI
import AppKit

struct SplitNetProfile: Codable, Equatable, Sendable {
    struct Policy: Codable, Equatable, Sendable {
        struct DNS: Codable, Equatable, Sendable {
            let servers: [String]
            let provider: String?
            let apply: Bool?
        }
        struct ChinaDirect: Codable, Equatable, Sendable {
            let enabled: Bool?
            let test_ip: String?
            let monitor_interval_seconds: Int?
        }
        let dns: DNS?
        let china_direct: ChinaDirect?
    }
    struct HostEntry: Codable, Equatable, Sendable {
        let ip: String
        let host: String
    }
    struct HostGroup: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let verified: String?
        let entries: [HostEntry]
    }

    let id: String
    let title: String
    let version: String
    let updated: String
    let summary: String
    let policy: Policy
    let hosts_groups: [HostGroup]

    var totalHostEntries: Int { hosts_groups.reduce(0) { $0 + $1.entries.count } }
    var dnsServers: [String] { policy.dns?.servers ?? ["223.5.5.5", "223.6.6.6"] }
    var monitorInterval: Int { policy.china_direct?.monitor_interval_seconds ?? 5 }

    static func load(from url: URL) -> SplitNetProfile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SplitNetProfile.self, from: data)
    }
}

struct SplitNetStatus: Equatable, Sendable {
    var daemonInstalled = false
    var daemonRunning = false
    var hostsManaged = false
    var hostsEntryCount = 0
    var lanGateway = ""
    var testInterface = ""
    var testNextHop = ""
    var wifiDNS = ""
    var prefixCount = 0
    var backupCount = 0
    var logExists = false
    var bundleAvailable = false

    var isActive: Bool { daemonInstalled || hostsManaged }

    var routeDirect: Bool {
        !testInterface.isEmpty && !testInterface.hasPrefix("utun") && !testNextHop.isEmpty && (lanGateway.isEmpty || testNextHop == lanGateway)
    }

    var routeSummary: String {
        if testInterface.isEmpty { return "未检测到路由" }
        if testInterface.hasPrefix("utun") { return "当前走 VPN（\(testInterface)），未直连" }
        if !testNextHop.isEmpty { return "直连本地网关 \(testNextHop)（\(testInterface)）" }
        return "直连接口 \(testInterface)"
    }

    /// 解析 `/etc/hosts` 中的 split-net 托管块，返回是否启用与条目数
    static func parseManagedHosts(_ text: String) -> (managed: Bool, count: Int) {
        let begin = "# >>> split-net"
        let end = "# <<< split-net"
        guard let bRange = text.range(of: begin),
              let eRange = text.range(of: end, range: bRange.upperBound..<text.endIndex) else {
            return (false, 0)
        }
        let block = text[bRange.upperBound..<eRange.lowerBound]
        var count = 0
        for line in block.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            if trimmed.split(whereSeparator: \.isWhitespace).count >= 2 { count += 1 }
        }
        return (true, count)
    }

    /// 解析 `route -n get <ip>` 的输出
    static func parseRouteGet(_ output: String) -> (gateway: String, iface: String) {
        var gw = "", iface = ""
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("gateway:") {
                gw = line.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("interface:") {
                iface = line.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return (gw, iface)
    }
}

enum SplitNetFeature {
    #if ENABLE_SPLIT_NET
    static let isEnabled = true
    #else
    static let isEnabled = false
    #endif
}

enum SplitNetService {
    static let plistPath = "/Library/LaunchDaemons/local.split-net.plist"
    static let hostsPath = "/etc/hosts"
    static let backupsPath = "/usr/local/var/split-net/backups"
    static let logPath = "/Library/Logs/split-net.log"
    static let testIP = "223.5.5.5"

    /// 定位打包在 App Resources 或源码目录下的 split-net 根目录（商业默认构建关闭时始终返回 nil）
    static func bundleRoot() -> URL? {
        #if ENABLE_SPLIT_NET
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("split-net")
            if fm.fileExists(atPath: bundled.appendingPathComponent("lib/mac/apply.sh").path) {
                return bundled
            }
        }
        let dev = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/split-net")
        if fm.fileExists(atPath: dev.appendingPathComponent("lib/mac/apply.sh").path) {
            return dev
        }
        return nil
        #else
        return nil
        #endif
    }

    static var userProfileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacOptimizer/split-net/profile.json")
    }

    static func activeProfileURL() -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: userProfileURL.path) { return userProfileURL }
        return bundleRoot()?.appendingPathComponent("config/profile.json")
    }

    static func ensureEditableProfile() -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: userProfileURL.path) { return userProfileURL }
        guard let src = bundleRoot()?.appendingPathComponent("config/profile.json") else { return nil }
        do {
            try fm.createDirectory(at: userProfileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: userProfileURL)
            return userProfileURL
        } catch {
            return nil
        }
    }

    static func resetCustomProfile(at url: URL = userProfileURL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        return (try? fm.removeItem(at: url)) != nil
    }

    static func countFiles(in dirPath: String) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: dirPath).filter { !$0.hasPrefix(".") }.count) ?? 0
    }

    /// 单引号安全转义（用于拼装传递给管理员 shell 的绝对路径）
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// AppleScript 字符串转义
    static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func buildApplyCommand(root: URL, profile: URL) -> String {
        let script = root.appendingPathComponent("lib/mac/apply.sh").path
        return "SPLIT_NET_PROFILE=\(shellQuote(profile.path)) /bin/bash \(shellQuote(script))"
    }

    static func buildUninstallCommand(root: URL) -> String {
        let script = root.appendingPathComponent("lib/mac/uninstall.sh").path
        return "/bin/bash \(shellQuote(script))"
    }

    /// 只读探测当前分流状态（不需要管理员权限）
    static func probeStatus() -> SplitNetStatus {
        let fm = FileManager.default
        var st = SplitNetStatus()
        let root = bundleRoot()
        st.bundleAvailable = root != nil
        st.daemonInstalled = fm.fileExists(atPath: plistPath)
        st.backupCount = countFiles(in: backupsPath)
        st.logExists = fm.fileExists(atPath: logPath)

        if st.daemonInstalled {
            let out = runReadOnly("/bin/launchctl", ["print", "system/local.split-net"])
            st.daemonRunning = out.contains("state = running") || out.contains("pid = ")
        }

        if let hostsText = try? String(contentsOfFile: hostsPath, encoding: .utf8) {
            let parsed = SplitNetStatus.parseManagedHosts(hostsText)
            st.hostsManaged = parsed.managed
            st.hostsEntryCount = parsed.count
        }

        if let prefixURL = root?.appendingPathComponent("data/cn-ipv4.txt"),
           let txt = try? String(contentsOf: prefixURL, encoding: .utf8) {
            st.prefixCount = txt.split(whereSeparator: \.isNewline).filter {
                guard let first = $0.first else { return false }
                return first >= "0" && first <= "9"
            }.count
        }

        let testRoute = SplitNetStatus.parseRouteGet(runReadOnly("/sbin/route", ["-n", "get", testIP]))
        st.testNextHop = testRoute.gateway
        st.testInterface = testRoute.iface

        let defRoute = SplitNetStatus.parseRouteGet(runReadOnly("/sbin/route", ["-n", "get", "default"]))
        if !defRoute.gateway.isEmpty && !defRoute.iface.hasPrefix("utun") {
            st.lanGateway = defRoute.gateway
        } else {
            for iface in ["en0", "en1", "en2", "en3"] {
                let r = SplitNetStatus.parseRouteGet(runReadOnly("/sbin/route", ["-n", "get", "-ifscope", iface, "default"]))
                if !r.gateway.isEmpty && !r.iface.hasPrefix("utun") {
                    st.lanGateway = r.gateway
                    break
                }
            }
        }

        let dnsOut = runReadOnly("/usr/sbin/networksetup", ["-getdnsservers", "Wi-Fi"])
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if dnsOut.first?.lowercased().contains("aren't any") == true {
            st.wifiDNS = "自动（DHCP）"
        } else {
            st.wifiDNS = dnsOut.joined(separator: " / ")
        }
        return st
    }

    private static func runReadOnly(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    /// 调起系统原生管理员授权弹窗执行特权脚本（在后台线程调用）
    static func runElevated(_ command: String) -> (ok: Bool, cancelled: Bool, output: String) {
        let appleScript = "do shell script \"\(appleScriptEscape(command))\" with administrator privileges"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", appleScript]
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
            p.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let combined = (out + "\n" + err).trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationStatus == 0 {
                return (true, false, combined)
            }
            let cancelled = err.contains("-128") || err.localizedCaseInsensitiveContains("User canceled")
            return (false, cancelled, combined)
        } catch {
            return (false, false, error.localizedDescription)
        }
    }
}

@MainActor
final class SplitNetStore: ObservableObject {
    static let shared = SplitNetStore()
    @Published private(set) var status = SplitNetStatus()
    @Published private(set) var profile: SplitNetProfile?
    @Published private(set) var busy = false
    @Published private(set) var busyLabel = ""
    @Published private(set) var note = ""
    @Published private(set) var noteKind: StateKind = .empty
    @Published private(set) var usingCustomProfile = false

    func refresh() {
        let customExists = FileManager.default.fileExists(atPath: SplitNetService.userProfileURL.path)
        usingCustomProfile = customExists
        if let url = SplitNetService.activeProfileURL() {
            profile = SplitNetProfile.load(from: url)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let st = SplitNetService.probeStatus()
            onMainActor { [weak self] in
                self?.status = st
            }
        }
    }

    func apply() {
        guard !busy else { return }
        guard let root = SplitNetService.bundleRoot(),
              let profURL = SplitNetService.activeProfileURL() else {
            noteKind = .failed
            note = "未找到内置分流规则文件，请重新安装应用"
            return
        }
        busy = true
        busyLabel = "正在应用国内直连路由、阿里 DNS 与防污染 Hosts（约 20–30 秒）…"
        noteKind = .loading
        note = busyLabel
        let cmd = SplitNetService.buildApplyCommand(root: root, profile: profURL)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = SplitNetService.runElevated(cmd)
            let st = SplitNetService.probeStatus()
            onMainActor { [weak self] in
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.status = st
                if res.ok {
                    self.noteKind = .done
                    self.note = "已完成国内直连分流优化（请重启浏览器/微信使新 Hosts 生效）"
                    ChangeLog.shared.add(
                        kind: .dns,
                        title: "应用国内直连与海外加速（split-net）",
                        detail: "已写入 \(st.hostsEntryCount) 条托管 Hosts、阿里 DNS 与 \(st.prefixCount) 条国内直连路由（每 5 秒自动守护）",
                        reversible: false,
                        restoreNote: "可在「网络诊断 › 分流优化」点一键卸载还原"
                    )
                    ToastCenter.shared.show("国内直连分流优化已生效", symbol: "checkmark.shield", tint: good)
                } else if res.cancelled {
                    self.noteKind = .empty
                    self.note = "已取消管理员授权，未修改系统网络配置"
                } else {
                    self.noteKind = .failed
                    let tail = res.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? "执行失败"
                    self.note = "应用失败：\(tail)"
                }
            }
        }
    }

    func uninstall() {
        guard !busy else { return }
        guard let root = SplitNetService.bundleRoot() else {
            noteKind = .failed
            note = "未找到内置卸载脚本，请重新安装应用"
            return
        }
        busy = true
        busyLabel = "正在卸载分流守护、移除托管 Hosts 并恢复备份 DNS…"
        noteKind = .loading
        note = busyLabel
        let cmd = SplitNetService.buildUninstallCommand(root: root)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = SplitNetService.runElevated(cmd)
            let st = SplitNetService.probeStatus()
            onMainActor { [weak self] in
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.status = st
                if res.ok {
                    self.noteKind = .done
                    self.note = "已卸载 split-net，托管 Hosts 与路由已移除并恢复原 DNS"
                    ChangeLog.shared.add(
                        kind: .dns,
                        title: "卸载国内直连与海外加速（split-net）",
                        detail: "已停止后台守护、移除托管 Hosts 与直连路由，并按备份恢复原 DNS",
                        reversible: false,
                        restoreNote: "可在「网络诊断 › 分流优化」随时重新应用"
                    )
                    ToastCenter.shared.show("已卸载国内直连分流配置", symbol: "arrow.uturn.backward", tint: accent)
                } else if res.cancelled {
                    self.noteKind = .empty
                    self.note = "已取消管理员授权，当前分流配置保持不变"
                } else {
                    self.noteKind = .failed
                    let tail = res.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? "执行失败"
                    self.note = "卸载失败：\(tail)"
                }
            }
        }
    }

    func openEditableProfile() {
        if let url = SplitNetService.ensureEditableProfile() {
            usingCustomProfile = true
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func resetCustomProfile() {
        if SplitNetService.resetCustomProfile() {
            usingCustomProfile = false
            if let url = SplitNetService.activeProfileURL() {
                profile = SplitNetProfile.load(from: url)
            }
            noteKind = .done
            note = "已恢复内置默认配置（重新应用后生效）"
            ToastCenter.shared.show("已恢复默认分流配置", symbol: "arrow.counterclockwise", tint: accent)
        }
    }

    func openDaemonLog() {
        let url = URL(fileURLWithPath: SplitNetService.logPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

struct SplitNetTab: View {
    @ObservedObject var store = SplitNetStore.shared

    var body: some View {
        let st = store.status
        VStack(alignment: .leading, spacing: 14) {
            InsetGroup(title: "国内直连与海外加速（split-net）", sub: "国内 IPv4 网段直连本地网关，海外常用服务走 VPN 并通过托管 Hosts 避免 DNS 污染；不修改 VPN 软件本身。") {
                SettingRow(symbol: "bolt.shield", tint: st.daemonRunning ? good : accent,
                           title: "后台分流守护（local.split-net）",
                           sub: st.daemonInstalled ? (st.daemonRunning ? "每 \(store.profile?.monitorInterval ?? 5) 秒核对网关与 DNS，切换 VPN 或换网络自动恢复" : "已安装但未运行，点击下方重新应用可恢复") : "未安装，点击下方「一键应用优化」启用") {
                    StatusPill(title: st.daemonRunning ? "运行中" : (st.daemonInstalled ? "已安装" : "未启用"),
                               tint: st.daemonRunning ? good : (st.daemonInstalled ? warn : DS.text.secondary))
                }
                Hairline().padding(.leading, 38)
                SettingRow(symbol: "arrow.triangle.branch", tint: st.routeDirect ? good : warn,
                           title: "国内探测路由（223.5.5.5）",
                           sub: st.routeSummary + (st.lanGateway.isEmpty ? "" : " · 局域网网关 \(st.lanGateway)")) {
                    StatusPill(title: st.routeDirect ? "国内直连" : (st.testInterface.hasPrefix("utun") ? "走 VPN" : "待检测"),
                               tint: st.routeDirect ? good : (st.testInterface.hasPrefix("utun") ? warn : DS.text.secondary))
                }
                Hairline().padding(.leading, 38)
                SettingRow(symbol: "doc.text", tint: accent,
                           title: "防污染托管 Hosts",
                           sub: st.hostsManaged ? "已写入 /etc/hosts（\(st.hostsEntryCount) 条托管记录），卸载时仅移除本段，不影响其它条目" : "尚未写入托管 Hosts（预设 \(store.profile?.totalHostEntries ?? 0) 条海外服务地址）") {
                    StatusPill(title: st.hostsManaged ? "已托管 \(st.hostsEntryCount) 条" : "未写入",
                               tint: st.hostsManaged ? good : DS.text.secondary)
                }
                Hairline().padding(.leading, 38)
                SettingRow(symbol: "network", tint: DS.metric.network,
                           title: "当前 Wi-Fi DNS",
                           sub: st.wifiDNS.isEmpty ? "未检测到 Wi-Fi DNS" : st.wifiDNS) {
                    Text("目标：\((store.profile?.dnsServers ?? ["223.5.5.5", "223.6.6.6"]).joined(separator: " / "))")
                        .font(DS.sub()).foregroundColor(DS.text.secondary)
                }
                Hairline().padding(.leading, 38)
                HStack(spacing: 8) {
                    Button { store.apply() } label: {
                        Label(store.busy ? "执行中…" : (st.isActive ? "重新应用 / 修复路由" : "一键应用优化"), systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PillButton())
                    .disabled(store.busy || !st.bundleAvailable)
                    .accessibilityIdentifier("splitnet.apply")

                    Button { store.uninstall() } label: {
                        Label("一键卸载还原", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(PillButton(filled: false))
                    .disabled(store.busy || !st.isActive)
                    .accessibilityIdentifier("splitnet.uninstall")

                    Button { store.refresh() } label: {
                        Label("刷新状态", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PillButton(filled: false))
                    .disabled(store.busy)
                    .accessibilityIdentifier("splitnet.refresh")

                    Spacer()

                    if st.logExists {
                        Button { store.openDaemonLog() } label: {
                            Label("查看日志", systemImage: "doc.plaintext")
                        }
                        .buttonStyle(PillButton(filled: false))
                        .disabled(store.busy)
                        .accessibilityIdentifier("splitnet.log")
                    }

                    if store.usingCustomProfile {
                        Button { store.resetCustomProfile() } label: {
                            Label("恢复默认配置", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(PillButton(filled: false))
                        .disabled(store.busy)
                        .accessibilityIdentifier("splitnet.profile.reset")
                    }

                    Button { store.openEditableProfile() } label: {
                        Label(store.usingCustomProfile ? "编辑自定义配置" : "自定义 Hosts 配置", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(PillButton(filled: false))
                    .disabled(store.busy)
                    .accessibilityIdentifier("splitnet.profile")
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
                if !store.note.isEmpty {
                    StateLine(kind: store.noteKind, text: store.note, id: "splitnet.state")
                        .padding(.horizontal, 8).padding(.bottom, 6)
                }
            }

            if let prof = store.profile {
                InsetGroup(title: "内置优化规则（v\(prof.version) · \(prof.updated)）",
                           sub: "首次应用自动备份 /etc/hosts 与原 DNS 至 /usr/local/var/split-net/backups" + (st.backupCount > 0 ? "（当前已有 \(st.backupCount) 份备份）" : "") + "；国内 IPv4 列表含 \(st.prefixCount > 0 ? "\(st.prefixCount)" : "4000+") 条网段（支持由 APNIC 公开数据构建生成）。") {
                    ForEach(Array(prof.hosts_groups.enumerated()), id: \.element.id) { idx, group in
                        if idx > 0 { Hairline().padding(.leading, 38) }
                        SettingRow(symbol: "globe", tint: accent,
                                   title: group.name,
                                   sub: group.entries.prefix(4).map(\.host).joined(separator: " · ") + (group.entries.count > 4 ? " 等 \(group.entries.count) 个域名" : "")) {
                            StatusPill(title: "\(group.entries.count) 条", tint: DS.text.secondary)
                        }
                    }
                }
            }
        }
        .onAppear { store.refresh() }
    }
}
