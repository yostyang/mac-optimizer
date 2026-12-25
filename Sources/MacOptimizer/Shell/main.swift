import SwiftUI
import AppKit
import Combine
@preconcurrency import UserNotifications

struct Proc { var pid: Int32 = 0; let cpu: Double; let rss: Double; let comm: String
    var name: String { (comm as NSString).lastPathComponent } }

struct AppUse { let name: String; let cpu: Double; let memGB: Double; let app: NSRunningApplication }

struct Issue: Identifiable { let id = UUID(); let title: String; let detail: String; let action: (() -> Void)?; var on: Bool; var verify: (() -> Bool)? = nil }

struct Row: Identifiable {
    let id = UUID()
    let icon: NSImage?
    let title: String
    let subtitle: String
    let actionTitle: String?
    let action: (() -> Void)?
    var verify: (() -> Bool)? = nil
    /// 2.16 N10：稳定标识（应用用进程号 + 启动时间）；没有时用标题。刷新后按它找回选中项，不沿用行号
    var key: String? = nil
    var monitorGroupID: String? = nil
    var stableKey: String { key ?? "title:" + title }
    var listID: String { monitorGroupID ?? id.uuidString }
}

enum LoginItems {
    enum ReadError: Error { case commandFailed, invalidOutput }
    // JSON 保留名称里的逗号、引号和换行；不按 osascript 的逗号分隔显示文本拆名称。
    static let listScript = "function run() { return JSON.stringify(Application('System Events').loginItems.name()); }"
    static let deleteScript = ["-e", "on run argv",
                               "-e", "tell application \"System Events\" to delete login item (item 1 of argv)",
                               "-e", "end run", "--"]

    static func names(using runner: CommandRunner = RealRunner()) -> Result<[String], ReadError> {
        let result = runner.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", listScript])
        guard result.code == 0 else { return .failure(.commandFailed) }
        guard let names = try? JSONDecoder().decode([String].self, from: Data(result.out.utf8)) else {
            return .failure(.invalidOutput)
        }
        return .success(names)
    }

    @discardableResult
    static func remove(_ name: String, using runner: CommandRunner = RealRunner()) -> Int32 {
        runner.run("/usr/bin/osascript", deleteScript + [name]).code
    }

    static func row(_ name: String, using runner: CommandRunner = RealRunner()) -> Row {
        Row(icon: nil, title: name, subtitle: "开机时自动启动", actionTitle: "禁止自启",
            action: { _ = remove(name, using: runner) }, verify: {
                guard case .success(let current) = names(using: runner) else { return false }
                return !current.contains(name)
            })
    }
}

enum Sys {
    /// 零子进程枚举当前可见进程（libproc PROC_PIDTASKALLINFO 替代 /bin/ps，快 50x-100x）
    static func procs() -> [Proc] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        let allSize = Int32(MemoryLayout<proc_taskallinfo>.size)
        var out: [Proc] = []
        out.reserveCapacity(Int(max(0, got)))
        let cpuByPid: [Int32: Double] = Readers.cachedProcCPU()
        for pid in pids.prefix(Int(max(0, got))) where pid > 0 {
            var all = proc_taskallinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &all, allSize) == allSize else { continue }
            let path = PidPath.path(pid)
            let comm: String
            if !path.isEmpty {
                comm = path
            } else {
                let bsdName = withUnsafeBytes(of: all.pbsd.pbi_name) { raw -> String in
                    let ptr = raw.bindMemory(to: CChar.self)
                    return ptr.first == 0 ? "" : String(cString: ptr.baseAddress!)
                }
                comm = bsdName.isEmpty ? "pid \(pid)" : bsdName
            }
            let rssKiB = Double(all.ptinfo.pti_resident_size) / 1024.0
            out.append(Proc(pid: pid, cpu: cpuByPid[pid] ?? 0, rss: rssKiB, comm: comm))
        }
        return out
    }
    static func cpu(_ names: [String], _ ps: [Proc]) -> Double { ps.filter { names.contains($0.name) }.reduce(0) { $0 + $1.cpu } }
    static func appUsage(_ ps: [Proc]) -> [AppUse] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { a -> AppUse? in
            guard let path = a.bundleURL?.path else { return nil }
            let mine = ps.filter { $0.comm.hasPrefix(path) }
            return AppUse(name: a.localizedName ?? (path as NSString).lastPathComponent, cpu: mine.reduce(0) { $0 + $1.cpu }, memGB: mine.reduce(0) { $0 + $1.rss } / 1048576, app: a)
        }.sorted { $0.memGB > $1.memGB }
    }
    static var browserWords: [String] { DiagnosticRules.current.browserKeywords }
    static func isBrowser(_ n: String) -> Bool { DiagnosticRules.isBrowser(n) }
    static func isVPN(_ n: String) -> Bool { DiagnosticRules.isVPN(n) }
    static func quitVMApps(_ targets: [NSRunningApplication]) { for app in targets { _ = app.terminate() } }
    static func quitClaude() { quitVMApps(NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.anthropic.claudefordesktop" }) }
    static func restartSpotlight() { _ = ProcessRunner.run("/usr/bin/killall", ["corespotlightd", "helpd", "mds_stores"]) }
    static func memoryFreePercentage(_ output: String) -> Int? {
        guard let line = output.split(whereSeparator: \.isNewline).first(where: { $0.contains("free percentage:") }),
              let value = line.split(separator: ":").last else { return nil }
        return Int(value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: ""))
    }
    static func vpnConflicts(_ apps: [AppUse]) -> [Issue] {
        guard apps.count > 1 else { return [] }
        return apps.map { item in
            let app = item.app
            return Issue(title: "多个 VPN 同时运行：\(item.name)",
                         detail: "请按需要保留客户端；不会自动选择要退出的 VPN", action: { _ = app.terminate() },
                         on: false, verify: { app.isTerminated })
        }
    }
    static let osMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    static func openAppearance() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension")!) }
    static func openA11y(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?" + pane)!) }
    static let vmName = "com.apple.Virtualization.VirtualMachine"
}

@MainActor
final class Model: ObservableObject {
    enum Phase { case idle, scanning, done, fixing }
    @Published var phase: Phase = .idle
    @Published var issues: [Issue] = []
    @Published var score = 100
    @Published var summary = ""
    @Published var log: [String] = []
    @Published var verdict: Verdict?
    var verificationTimeout: TimeInterval = 8

    func scan(keepLog: Bool = false) {
        if !keepLog { log = [] }
        phase = .scanning
        let rules = DiagnosticRules.current
        DispatchQueue.global().async {
            let ps = Sys.procs()
            let apps = Sys.appUsage(ps)
            var iss: [Issue] = []; var pen = 0
            let load = Readers.loadAvg().first ?? 0
            let memFree = Readers.memoryFreePercent()
            let days = Int(ProcessInfo.processInfo.systemUptime / 86400)
            let cores = Double(ProcessInfo.processInfo.activeProcessorCount)

            let sp = Sys.cpu(["corespotlightd", "helpd", "mds_stores"], ps)
            if sp > 40 { pen += 15; iss.append(Issue(title: "Spotlight 索引卡住", detail: "占用 \(Int(sp))% CPU，重启它不会丢任何数据", action: Sys.restartSpotlight, on: true, verify: { ps.filter { ["corespotlightd", "helpd", "mds_stores"].contains($0.name) }.allSatisfy { !OperationCheck.processExists($0.pid) } })) }

            let vm = ps.filter { $0.name == Sys.vmName }
            if !vm.isEmpty {
                let c = vm.reduce(0) { $0 + $1.cpu }, g = vm.reduce(0) { $0 + $1.rss } / 1048576
                let vmOwners = DiagnosticRules.vmOwnerApps(in: NSWorkspace.shared.runningApplications, config: rules)
                let ownerNames = vmOwners.compactMap(\.localizedName)
                let ownerTag = ownerNames.isEmpty ? "" : "（" + ownerNames.joined(separator: " / ") + "）"
                if c > 50 { pen += 20 } else { pen += 5 }
                iss.append(Issue(title: "后台虚拟机在运行" + ownerTag, detail: String(format: "占用 %.0f%% CPU、%.1f GB 内存；没有任务在跑就可以退出", c, g), action: vmOwners.isEmpty ? nil : { Sys.quitVMApps(vmOwners) }, on: c > 50 && !vmOwners.isEmpty, verify: { vmOwners.allSatisfy(\.isTerminated) }))
            }

            let vpns = apps.filter { DiagnosticRules.isVPN($0.name, config: rules) }
            if vpns.count > 1 {
                pen += 10
                iss.append(contentsOf: Sys.vpnConflicts(vpns))
            }

            let browsers = apps.filter { DiagnosticRules.isBrowser($0.name, config: rules) }
            if browsers.count > 1 {
                pen += 10
                for b in browsers { let a = b.app; iss.append(Issue(title: "浏览器：\(b.name)", detail: String(format: "占用 %.1f GB 内存（同时开着 %d 个浏览器）", b.memGB, browsers.count), action: { _ = a.terminate() }, on: false, verify: { a.isTerminated })) }
            }
            for h in apps where DiagnosticRules.isHighMemory(h.memGB, appName: h.name, config: rules) {
                let a = h.app; iss.append(Issue(title: "占内存较多：\(h.name)", detail: String(format: "占用 %.1f GB 内存", h.memGB), action: { _ = a.terminate() }, on: false, verify: { a.isTerminated }))
            }
            if memFree < 20 { pen += 20 } else if memFree < 40 { pen += 8 }
            if load > cores { pen += 10 }
            let ws = Sys.cpu(["WindowServer"], ps)
            if days >= 14 || ws > 60 {
                pen += days >= 14 ? 8 : 5
                iss.append(Issue(title: "系统已连续运行 \(days) 天", detail: String(format: "WindowServer 当前占用 %.0f%% CPU，跑久了会让鼠标、视频变卡，找时间重启一次最有效", ws), action: nil, on: false))
            }
            var memory = Snapshot(); Readers.memory(into: &memory)
            let s = String(format: "开机 %d 天 · 负载 %.1f · 内存压力：%@", days, load, Fmt.pressure(memory.memPressure).0)
            let v = Diagnosis.make(Diagnosis.input(ps, memFreePct: memFree, load: load))
            let finalIssuesBox = LockedBox(iss)
            let finalScore = max(0, 100 - pen)
            onMainActor {
                self.issues = finalIssuesBox.value; self.score = finalScore; self.summary = s; self.verdict = v; self.phase = .done
            }
        }
    }

    /// 用户确认后执行，并等待进程状态核验，不把发出请求当成成功。
    func apply(_ f: Fix) {
        guard phase != .fixing else { return }
        if case .displayTips = f { _ = FixRunner.run(f); return }
        phase = .fixing
        if !FixRunner.perform(f, completion: { _, message in self.log = [message]; self.scan(keepLog: true) }) { phase = .done }
    }

    func fix() {
        guard phase != .fixing else { return }
        let selected = issues.filter { $0.on && $0.action != nil }
        guard !selected.isEmpty, FixRunner.confirm("处理选中的 \(selected.count) 项？", selected.map(\.title).joined(separator: "、") + "。应用只会正常退出，未保存内容可能阻止退出。", "处理") else { return }
        phase = .fixing; log = []
        runNextFix(selected, index: 0)
    }

    private func runNextFix(_ selected: [Issue], index: Int) {
        guard index < selected.count else { scan(keepLog: true); return }
        let issue = selected[index]
        let title = issue.title
        let actionBox = LockedBox(issue.action)
        let verifyBox = LockedBox(issue.verify)
        let selectedBox = LockedBox(selected)
        DispatchQueue.global(qos: .userInitiated).async {
            actionBox.value?()
            onMainActor {
                guard let verify = verifyBox.value else {
                    self.log.append("已发起：" + title + "，请手动核对结果")
                    self.runNextFix(selectedBox.value, index: index + 1)
                    return
                }
                let checkBox = LockedBox(verify)
                OperationCheck.wait(timeout: self.verificationTimeout, until: { checkBox.value() }) { done in
                    self.log.append(OperationCheck.message(title: title, verified: done))
                    if done { CleanStats.shared.addOptimized(1) }
                    self.runNextFix(selectedBox.value, index: index + 1)
                }
            }
        }
    }

}

enum Loaders {
    /// 应用的稳定标识：进程号 + 启动时间（应用退出后再开，或进程号被复用，都算另一个对象）
    static func appKey(_ a: NSRunningApplication) -> String {
        "app:\(a.processIdentifier):" + (a.launchDate.map { String(Int($0.timeIntervalSince1970)) } ?? "?")
    }
    static func resourceRows(_ snap: ProcSnapshot) -> [Row] {
        let rules = DiagnosticRules.current
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        let byPath = Dictionary(grouping: running) { $0.bundleURL?.path ?? "" }
        return snap.resourceApps(paths: Set(byPath.keys)).compactMap { group -> Row? in
            guard let path = group.bundlePath, let apps = byPath[path], let app = apps.first else { return nil }
            let name = app.localizedName ?? group.name
            let pid = app.processIdentifier
            let member = group.children.first { $0.id == pid }
            let canQuit = apps.count == 1 && pid != getpid() && member?.startTime != nil
                && !DiagnosticRules.isIgnored(name, config: rules) && !DiagnosticRules.isIgnored(group.name, config: rules)
            let change = ProcGrowthTracker.formatDelta(group.memDeltaMB, isNew: group.hasNewProcess)
            let period = group.memDeltaMB == nil ? change : "近 \(Int(group.coverageSeconds)) 秒 \(change)"
            return Row(icon: app.icon, title: name,
                       subtitle: "内存 \(Fmt.mem(group.memMB)) · CPU \(String(format: "%.1f%%", group.cpu)) · \(period)",
                       actionTitle: canQuit ? "退出" : nil, action: canQuit ? {
                           guard let member, !app.isTerminated,
                                 ProcIdentity.check(member.identityKey, pid: pid, name: name) == nil,
                                 !DiagnosticRules.isIgnored(name), !DiagnosticRules.isIgnored(group.name) else { return }
                           _ = app.terminate()
                       } : nil, verify: { app.isTerminated }, key: appKey(app), monitorGroupID: group.id)
        }
    }

    static func rows(_ id: ToolKind, snapshot: ProcSnapshot) -> [Row] {
        let ps = id == .resources ? [] : Sys.procs()
        switch id {
        case .resources:
            return resourceRows(snapshot)
        case .startup:
            switch LoginItems.names() {
            case .success(let names): return names.map { LoginItems.row($0) }
            case .failure:
                return [Row(icon: nil, title: "无法读取登录项", subtitle: "读取失败或未获得系统权限，请检查系统提示后刷新", actionTitle: nil, action: nil)]
            }
        case .browsers:
            return Sys.appUsage(ps).filter { Sys.isBrowser($0.name) }.map { u in let a = u.app
                return Row(icon: a.icon, title: u.name, subtitle: String(format: "占用 %.1f GB 内存", u.memGB), actionTitle: "退出", action: { _ = a.terminate() }, verify: { a.isTerminated }, key: Loaders.appKey(a)) }
        case .spotlight:
            let sp = Sys.cpu(["corespotlightd", "helpd", "mds_stores"], ps)
            let targets = ps.filter { ["corespotlightd", "helpd", "mds_stores"].contains($0.name) }.map(\.pid)
            return [Row(icon: nil, title: "Spotlight 索引服务", subtitle: String(format: "当前占用 %.0f%% CPU，", sp) + (sp > 40 ? "可能卡住了，建议重启" : "状态正常"), actionTitle: targets.isEmpty ? nil : "重启索引", action: Sys.restartSpotlight,
                        verify: { !targets.isEmpty && targets.allSatisfy { !OperationCheck.processExists($0) } })]
        case .virtualMachines:
            let vm = ps.filter { $0.name == Sys.vmName }
            if vm.isEmpty { return [] }
            let targets = DiagnosticRules.vmOwnerApps(in: NSWorkspace.shared.runningApplications)
            let names = targets.compactMap(\.localizedName).joined(separator: " / ")
            return [Row(icon: nil, title: names.isEmpty ? "后台虚拟机" : "虚拟机（\(names)）", subtitle: String(format: "占用 %.0f%% CPU、%.1f GB 内存", vm.reduce(0) { $0 + $1.cpu }, vm.reduce(0) { $0 + $1.rss } / 1048576), actionTitle: targets.isEmpty ? nil : "退出宿主机应用", action: { Sys.quitVMApps(targets) },
                        verify: { !targets.isEmpty && targets.allSatisfy { $0.isTerminated } })]
        case .vpn:
            let v = Sys.appUsage(ps).filter { Sys.isVPN($0.name) }
            return v.map { u in let a = u.app
                return Row(icon: a.icon, title: u.name, subtitle: v.count > 1 ? "⚠️ 同时开着 \(v.count) 个 VPN，建议只留一个" : "运行中", actionTitle: "退出", action: { _ = a.terminate() }, verify: { a.isTerminated }, key: Loaders.appKey(a)) }
        case .displayPerformance:
            let ws = Sys.cpu(["WindowServer"], ps)
            let tr = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency, mo = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let v = Sys.osMajor
            var r: [Row] = []
            // macOS 26 起有 Liquid Glass：26 是「透明 / 着色」两档，27 起改成「外观」里的滑块
            if v >= 27 {
                r.append(Row(icon: nil, title: "调低 Liquid Glass 透明感", subtitle: "在「外观」里把 Liquid Glass 滑块往右拖，菜单、侧边栏会更不透明，渲染更轻", actionTitle: "去设置", action: Sys.openAppearance))
            } else if v == 26 {
                r.append(Row(icon: nil, title: "Liquid Glass 改为「着色」", subtitle: "在「外观」里把 Liquid Glass 从「透明」改成「着色」，减少玻璃效果", actionTitle: "去设置", action: Sys.openAppearance))
            }
            r.append(Row(icon: nil, title: "降低透明度" + (tr ? "（已开启 ✓）" : ""), subtitle: (v >= 26 ? "比上面那项更彻底，几乎去掉所有透明效果。" : "关掉窗口毛玻璃效果，大屏幕上能明显减轻渲染负担。") + "位置：无障碍 › 显示 › 降低透明度", actionTitle: tr ? nil : "去开启", action: { Sys.openA11y("Display") }))
            // 「减弱动态效果」在 macOS 26 起移到了 无障碍 › 动态效果，之前在 无障碍 › 显示
            r.append(Row(icon: nil, title: "减弱动态效果" + (mo ? "（已开启 ✓）" : ""), subtitle: "减少切换桌面、打开窗口时的动画。位置：" + (v >= 26 ? "无障碍 › 动态效果 › 减弱动态效果" : "无障碍 › 显示 › 减弱动态效果"), actionTitle: mo ? nil : "去开启", action: { Sys.openA11y(v >= 26 ? "Motion" : "Display") }))
            return r + [
                    Row(icon: nil, title: "WindowServer（负责画面渲染）", subtitle: String(format: "当前占用 %.0f%% CPU，已运行 %d 天", ws, Int(ProcessInfo.processInfo.systemUptime / 86400)), actionTitle: nil, action: nil)]
        }
    }
}

// MARK: - 视觉风格（v2.5：中性灰阶 + 品牌紫）
// 品牌紫取自 App 图标那道弧线（浅色 #6B5CFA，深色提亮到 #7C6BFF，保证深色下按钮底色仍压得住白字）。
// 文字用的紫单独一档：深色下用更浅的 #A99BFF，避免对比度不足。
let accent = dyn(NSColor(srgbRed: 0x6E / 255.0, green: 0x5B / 255.0, blue: 0xFF / 255.0, alpha: 1),
                 NSColor(srgbRed: 0x91 / 255.0, green: 0x82 / 255.0, blue: 0xFF / 255.0, alpha: 1))
let accentText = dyn(NSColor(srgbRed: 0x5B / 255.0, green: 0x4B / 255.0, blue: 0xE8 / 255.0, alpha: 1),
                     NSColor(srgbRed: 0xB4 / 255.0, green: 0xA8 / 255.0, blue: 1.0, alpha: 1))
/// 青蓝色只留给图表的数据线，不再和品牌紫抢眼
let accent2 = dyn(NSColor(srgbRed: 0.14, green: 0.72, blue: 0.96, alpha: 1),
                  NSColor(srgbRed: 0.34, green: 0.80, blue: 1.0, alpha: 1))
/// 状态色单独一套：绿 / 橙 / 红只表示正常、注意、危险（浅色同时满足 ≥3:1 图形对比度，深色高明度清亮）
/// 2.16 N2：AppKit 绘制（菜单栏电池、合并图标）与 SwiftUI 共用同一组状态图形色
let goodNS = dynNS(NSColor(srgbRed: 0x09 / 255.0, green: 0x92 / 255.0, blue: 0x68 / 255.0, alpha: 1),
                   NSColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1))
let warnNS = dynNS(NSColor(srgbRed: 0xC2 / 255.0, green: 0x6A / 255.0, blue: 0x00 / 255.0, alpha: 1),
                   NSColor(srgbRed: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0, alpha: 1))
let badNS = dynNS(NSColor(srgbRed: 0xE0 / 255.0, green: 0x31 / 255.0, blue: 0x31 / 255.0, alpha: 1),
                  NSColor(srgbRed: 0xFB / 255.0, green: 0x71 / 255.0, blue: 0x85 / 255.0, alpha: 1))
let good = Color(nsColor: goodNS)
let warn = Color(nsColor: warnNS)
let bad = Color(nsColor: badNS)
func dynNS(_ light: NSColor, _ dark: NSColor) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map { [.darkAqua, .vibrantDark].contains($0) } == true ? dark : light }
}
func dyn(_ light: NSColor, _ dark: NSColor) -> Color { Color(nsColor: dynNS(light, dark)) }
/// 页面和卡片背景：中性灰阶，深色接近图标的深蓝黑
let pageBG = DS.window
let cardBG = DS.card

struct CardBG: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(DS.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.r.card, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [DS.rim, .clear], startPoint: .top, endPoint: .center),
                    lineWidth: 1
                )
        )
        .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
    }
}
extension View { func card() -> some View { modifier(CardBG()) } }

struct PillButton: ButtonStyle {
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, filled: filled)
    }
}
/// 2.16：自定义 ButtonStyle 不会自动显示禁用态。禁用时改为浅底 + 次级文字（仍 ≥ 4.5:1，由 N1 检测），
/// 不再靠调用方各自 `.opacity(0.5)`（半透明文字对比度不达标）。
private struct PillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let filled: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        let solid = filled && enabled
        configuration.label.font(DS.body(.medium))
            .foregroundColor(solid ? DS.text.onSelection : (enabled ? .primary : DS.text.secondary))
            .contrastTarget(enabled ? (filled ? "pill.filled" : "pill.plain") : "pill.disabled")
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                .fill(solid ? AnyShapeStyle(DS.selectionFill) : AnyShapeStyle(Color.primary.opacity(enabled ? 0.06 : 0.04))))
            .overlay(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                .strokeBorder(solid ? Color.clear : DS.border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

// MARK: - 概览
struct MetricCard: View {
    let icon: String; let title: String; let value: String; let note: String; let frac: Double; let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                IconBadge(symbol: icon, tint: color, size: DS.Icon.compact)
                Text(title).font(DS.sub()).foregroundColor(DS.text.secondary)
                Spacer()
            }
            Text(value).font(DS.num(17, .semibold))
            Bar(frac: frac, color: color, height: 3)
            Text(note).font(DS.cap()).foregroundColor(DS.text.secondary).lineLimit(1)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}

struct CheckupCard: View {
    @ObservedObject var m: Model
    @State private var expanded = false
    static let folded = 3
    var busy: Bool { m.phase == .scanning || m.phase == .fixing }
    var selected: Int { m.issues.filter { $0.on && $0.action != nil }.count }
    var levelColor: Color { guard m.phase == .done, let v = m.verdict else { return accent }; return [good, warn, bad][v.level.rawValue] }
    var headline: String {
        switch m.phase {
        case .idle: return "一键体检"
        case .scanning: return "正在检查…"
        case .fixing: return "正在处理…"
        case .done: if let v = m.verdict { return v.title + "：" + v.reason }; return m.score >= 80 ? "不卡" : "有点卡"
        }
    }
    var sub: String {
        guard m.phase == .done else { return "打开概览就自动检查：卡不卡、为什么、怎么处理" }
        let note = m.verdict?.note ?? ""
        return "健康分 \(m.score) · " + (note.isEmpty ? "" : note + " · ") + m.summary
    }
    var icon: String {
        guard m.phase == .done, let v = m.verdict else { return "waveform.path.ecg" }
        return ["checkmark.seal.fill", "exclamationmark.triangle.fill", "flame.fill"][v.level.rawValue]
    }
    var fix: Fix { m.phase == .done ? (m.verdict?.fix ?? .none) : .none }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 结论：一行说清卡不卡、为什么
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: DS.r.card, style: .continuous)
                        .fill(levelColor.opacity(0.14)).frame(width: 34, height: 34)
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundColor(levelColor) }   // 图标
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(DS.title()).fixedSize(horizontal: false, vertical: true).contrastTarget("page.title", .largeText).accessibilityIdentifier("verdict.title")
                    Text(sub).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let t = fix.title {
                    Button(t) { m.apply(fix) }.buttonStyle(PillButton()).accessibilityIdentifier("verdict.fix")
                }
                Button(m.phase == .done ? "重新体检" : "开始体检") { m.scan() }
                    .buttonStyle(PillButton(filled: false)).disabled(busy)
                    .accessibilityIdentifier("verdict.rescan")
            }
            // 问题清单：Raycast 列表样式
            if m.phase == .done && !m.issues.isEmpty {
                let shown = min(m.issues.count, expanded ? m.issues.count : Self.folded)
                VStack(spacing: 1) {
                    ForEach(0..<shown, id: \.self) { idx in
                        let i = m.issues[idx]
                        HStack(spacing: 10) {
                            IconBadge(symbol: i.action != nil ? "exclamationmark" : "info",
                                      tint: i.action != nil ? warn : Color(nsColor: .tertiaryLabelColor), size: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.title).font(DS.body(.medium))
                                Text(i.detail).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            if i.action != nil {
                                Toggle("", isOn: $m.issues[idx].on).toggleStyle(.switch).controlSize(.small)
                                    .labelsHidden().tint(accent)
                            } else {
                                Text("建议").font(DS.cap()).foregroundColor(DS.text.secondary)
                            }
                        }.padding(.horizontal, 8).padding(.vertical, 7)
                        if idx + 1 < shown { Hairline().padding(.leading, 36) }
                    }
                }.padding(.vertical, 4).background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(DS.card))
            }
            if m.phase == .done && (m.issues.count > Self.folded || selected > 0) {
                HStack(spacing: 10) {
                    if m.issues.count > Self.folded {
                        Button(expanded ? "收起" : "查看全部 \(m.issues.count) 项") { expanded.toggle() }
                            .buttonStyle(.plain).font(DS.sub(.medium)).foregroundColor(accentText)
                            .accessibilityIdentifier("checkup.more")
                    }
                    Spacer()
                    if selected > 0 {
                        Button("处理所选（\(selected)）") { m.fix() }.buttonStyle(PillButton(filled: false))
                            .accessibilityIdentifier("checkup.fixSelected")
                    }
                }
            }
        }
        // 处理结果不再堆在卡片里，改成底部 Toast
        .onChange(of: m.log) { log in
            guard let last = log.last else { return }
            ToastCenter.shared.show(last.replacingOccurrences(of: "✔ ", with: ""),
                                    symbol: last.hasPrefix("✔") ? "checkmark.circle.fill" : "info.circle.fill",
                                    tint: last.hasPrefix("✔") ? good : warn)
        }
    }
}

struct Overview: View {
    @ObservedObject var m: Model
    @ObservedObject var mon: Monitor
    var body: some View {
        let s = mon.s
        PageScaffold(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader(title: "概览")
                KPIStrip(items: [
                    MetricStat("CPU · 1 分钟负载", s.uptime > 0 ? String(format: "%.2f · %d 核", s.load.first ?? 0, ProcessInfo.processInfo.activeProcessorCount) : "等待采样"),
                    MetricStat("内存压力", s.memTotalGB > 0 ? Fmt.pressure(s.memPressure).0 + String(format: " · %.1f / %.0f GiB", s.memUsedGB, s.memTotalGB) : "等待采样"),
                    MetricStat("连续运行", s.uptime > 0 ? Fmt.uptime(s.uptime) : "等待采样")
                ])
            }
        } details: {
            VStack(alignment: .leading, spacing: 14) {
                WorkScenesStrip()
                CheckupCard(m: m)
            }
        }
        .onAppear { if m.phase == .idle { m.scan() } }   // 打开概览就体检
    }
}

// MARK: - 工具页（列表 + 详情）
struct ToolPage: View {
    let feature: Feature
    let monitor: Monitor
    @StateObject private var operation = ToolOperation()
    @State private var rows: [Row] = []
    @State private var loading = true
    @State private var loadedAt: Date?
    /// 2.16 N10：按稳定标识记住选中项；刷新后找不到就清除选择并说明，不把操作转给同一行号的另一项
    @State private var selKey: String?
    var page: Page { .tool(feature.id) }
    var selIndex: Int? { selKey.flatMap { k in rows.firstIndex { $0.stableKey == k } } }
    var current: Row? { selIndex.map { rows[$0] } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: feature.title, sub: feature.sub) {
                Button { loading = true; reload() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .buttonStyle(PillButton(filled: false))
                    .disabled(operation.busy)
            }
            if loading {
                StateLine(kind: .loading, text: "正在读取「\(feature.title)」", id: "tool.state").padding(.top, 8)
                Spacer()
            } else if rows.isEmpty && feature.id == .resources {
                StateLine(kind: .unknown, text: "未取得可显示的应用读数", id: "resources.empty")
                Spacer()
            } else if rows.isEmpty {
                EmptyState(symbol: "checkmark.seal.fill", title: "一切正常", sub: "没有需要处理的项目")
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 1) {
                            ForEach(rows, id: \.listID) { r in
                                let on = selKey == r.stableKey
                                ListRow(icon: r.icon, symbol: feature.icon, title: r.title, subtitle: r.subtitle,
                                        selected: on, action: { select(r) }) {
                                    if let t = r.actionTitle {
                                        Text(t).font(DS.cap()).foregroundColor(on ? DS.text.onSelectionSecondary : DS.text.secondary)
                                    }
                                }
                            }
                        }.padding(6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).card()
                    detail.frame(width: 280)
                }
            }
        }
        .padding(20)
        .onReceive(monitor.$s.map(\.procSnap).removeDuplicates(by: { $0.updatedAt == $1.updatedAt })) { snap in
            guard feature.id == .resources, let updated = snap.updatedAt, updated != loadedAt,
                  Date().timeIntervalSince(updated) < Monitor.lightInterval, !operation.busy else { return }
            updateRows(Loaders.rows(.resources, snapshot: snap), at: updated)
        }
        .onAppear {
            if feature.id == .resources {
                monitor.resourcesShown = true
                if !monitor.detail || monitor.interval == 0 { monitor.sampleNow() }
            } else { reload() }
            Shell.shared.listHandler = { e in
                guard !rows.isEmpty else { return false }
                switch e.keyCode {
                case Key.down: select(rows[min((selIndex ?? -1) + 1, rows.count - 1)]); return true
                case Key.up: select(rows[max((selIndex ?? 1) - 1, 0)]); return true
                case Key.enter, Key.keypadEnter: if let r = current { run(r) }; return true
                default: return false
                }
            }
        }
        .onDisappear {
            if feature.id == .resources { monitor.resourcesShown = false }
            Shell.shared.listHandler = nil
            FooterContext.shared.clear(page: page)
        }
    }
    var detail: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let r = current {
                HStack(spacing: 8) {
                    RowIcon(icon: r.icon, symbol: feature.icon, size: 26)
                    Text(r.title).font(DS.body(.semibold)).lineLimit(2)
                }
                Text(r.subtitle).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                if let groupID = r.monitorGroupID {
                    Button("查看进程明细") {
                        Nav.shared.inspectAppID = groupID
                        Nav.shared.sel = .monitor
                    }.buttonStyle(PillButton(filled: false)).accessibilityIdentifier("resources.inspect")
                }
                Hairline()
                if let t = r.actionTitle, r.action != nil {
                    Button(operation.busy ? "正在核对…" : t) { run(r) }.buttonStyle(PillButton()).frame(maxWidth: .infinity)
                        .disabled(operation.busy)
                    HStack(spacing: 6) { Kbd(text: "↵"); Text("主操作").font(DS.cap()).foregroundColor(DS.text.secondary) }
                } else {
                    Text("这项不需要处理").font(DS.sub()).foregroundColor(DS.text.secondary)
                }
                Spacer(minLength: 0)
                if !operation.note.isEmpty {
                    StateLine(kind: operation.stateKind, text: operation.note,
                              actions: operation.stateKind == .unknown ? [.refresh { loading = true; reload() }] : [], id: "tool.operation.status")
                }
                Text("列表共 \(rows.count) 项 · ↑↓ 选择" + (loadedAt.map { " · 更新于 " + Fmt.ago($0) } ?? "")).font(DS.cap()).foregroundColor(DS.text.secondary)
            } else {
                EmptyState(symbol: feature.icon, title: "选择一项", sub: "列表共 \(rows.count) 项 · ↑↓ 选择")
            }
        }
        .padding(12).frame(maxHeight: .infinity, alignment: .topLeading).card()
    }
    func select(_ r: Row) {
        selKey = r.stableKey
        publish()
    }
    /// 把当前选中项交给底栏：名称、类型、主操作（与详情区同一个动作）
    func publish() {
        guard let r = current else { FooterContext.shared.clear(page: page); return }
        let key = r.stableKey, title = r.title
        let primary = (r.actionTitle != nil && r.action != nil) ? CmdAction(title: (r.actionTitle ?? "") + " " + r.title, short: r.actionTitle, destructive: true, run: {
            // 执行时按稳定标识重新取行（列表可能刚刷新过）
            if let now = rows.first(where: { $0.stableKey == key }) { run(now) }
        }) : nil
        FooterContext.shared.set(FooterObject(page: page, id: key, name: title, type: feature.title + "项", primary: primary, more: [
            CmdAction(title: "复制名称", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(title, forType: .string) }),
            CmdAction(title: "刷新列表", run: { loading = true; reload() }),
        ], verify: { rows.contains { $0.stableKey == key } ? nil : "「\(title)」已不在列表中，已取消选择" }))
    }
    func run(_ r: Row) {
        guard !operation.busy, let t = r.actionTitle, r.action != nil else { return }
        // 执行前再核对：选中的对象仍在当前列表里（按稳定标识，不按行号）
        guard rows.contains(where: { $0.stableKey == r.stableKey }) else { FooterContext.shared.clear(page: page, note: "「\(r.title)」已不在列表中，没有执行"); return }
        guard FixRunner.confirm(t + "？", r.title + "。操作后会重新读取列表；未确认的结果不会计入优化统计。", t) else { return }
        ToastCenter.shared.show("正在执行：" + r.title, symbol: "clock", tint: accent)
        operation.perform(r) { verified, message in
            ToastCenter.shared.show(message, symbol: verified ? "checkmark.circle" : "info.circle", tint: verified ? good : accent)
            reload()
        }
    }
    func reload() {
        let id = feature.id
        if id == .resources { monitor.sampleNow(); return }
        DispatchQueue.global().async {
            let box = LockedBox(Loaders.rows(id, snapshot: ProcSnapshot()))
            onMainActor { updateRows(box.value, at: Date()) }
        }
    }

    func updateRows(_ r: [Row], at date: Date?) {
        let firstLoad = loadedAt == nil
        rows = r; loading = false; loadedAt = date
        if let k = selKey, !r.contains(where: { $0.stableKey == k }) {
            let name = FooterContext.shared.current(page)?.name ?? "选中的项"
            selKey = nil
            FooterContext.shared.clear(page: page, note: "「\(name)」已不在列表中，已取消选择")
        } else if selKey == nil, (firstLoad || feature.id != .resources), let first = r.first {
            selKey = first.stableKey
        }
        publish()
    }
}

// MARK: - 窗口
enum Layout {
    static let minSize = NSSize(width: 1080, height: 720)
    static let idealSize = NSSize(width: 1180, height: 780)
    /// 默认窗口大小：理想尺寸，但不超过屏幕可用区域
    static func defaultSize(for screen: NSScreen?) -> NSSize {
        let vf = screen?.visibleFrame.size ?? idealSize
        return NSSize(width: max(min(idealSize.width, vf.width - 40), min(minSize.width, vf.width)), height: max(min(idealSize.height, vf.height - 40), min(minSize.height, vf.height)))
    }
}
@MainActor final class Nav: ObservableObject { static let shared = Nav(); @Published var sel: Page = .overview; @Published var netTab = 0; var inspectAppID: String? }
struct RootView: View {
    @StateObject private var m = Model()
    // 不在顶层 RootView 订阅 Monitor，避免每 2 秒触发非监控页整棵 SwiftUI 树失效
    let mon: Monitor
    @ObservedObject var nav: Nav
    @ObservedObject var shell: Shell
    @ObservedObject var license = LicenseManager.shared
    @ObservedObject var onboarding = OnboardingStore.shared
    private let env: AppEnvironment

    init(env: AppEnvironment = .live) {
        self.env = env
        self.mon = env.monitor
        self.nav = env.nav
        self.shell = env.shell
    }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(sel: $nav.sel)
            VStack(spacing: 0) {
                TopBar()
                ZStack {
                    page.background(Vibrancy(material: .underWindowBackground, solid: DS.window))
                    if shell.searching {
                        SearchResults().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .background(Vibrancy(material: .underWindowBackground, solid: DS.window))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                BottomBar()
            }
        }
        .environmentObject(env)
        .background(Vibrancy(material: .underWindowBackground, solid: DS.window))
        .overlay(alignment: .bottom) { ToastHost() }
        .overlay { if shell.actionsFor != nil { ActionPanel() } }
        .background(KeyRouter())
        .onAppear {
            shell.model = m
            onboarding.checkOnLaunch()
            Task { await license.validateIfNeeded() }
        }
        .sheet(isPresented: $license.showPaywall) {
            ProPaywallView { license.showPaywall = false }
        }
        .sheet(isPresented: $onboarding.shouldShow) {
            FirstRunWelcomeSheet(
                onGoClean: {
                    nav.sel = .clean
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CleanStore.shared.scan() }
                },
                onGoScenes: {
                    nav.sel = .overview
                }
            )
        }
        .frame(minWidth: Layout.minSize.width, maxWidth: .infinity, minHeight: Layout.minSize.height, maxHeight: .infinity)
        .ignoresSafeArea()
    }
    @ViewBuilder var page: some View {
        Group {
            switch nav.sel {
            case .overview: Overview(m: m, mon: mon)
            case .monitor: DashboardView(m: mon)
            case .battery: BatteryPage(m: mon)
            case .display: DisplayPage()
            case .network: NetworkPage()
            case .clean: CleanPage()
            case .changes: ChangesPage()
            case .settings: SettingsPage()
            case .split: SplitPage()
            case .tool(let kind):
                if let feature = features.first(where: { $0.id == kind }) {
                    ToolPage(feature: feature, monitor: mon).id(kind)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        let args = CommandLine.arguments
        #if MO_TESTS
        if args.contains("--test-prime-parent-ax") { exit(MOTests.primeParentAX()) }
        #endif
        if args.contains("--read-capabilities") { HardwareCapabilities.printSnapshot(); exit(0) }
        if args.contains("--read-classic-batteries") { RealBTSource.printClassicSnapshot(); exit(0) }
        if args.contains("--read-keychron-battery") { KeychronHID.printSnapshot(); exit(0) }
        #if MO_TESTS
        if args.contains("--dump-keychron-hid") { KeychronHID.dumpHID(); exit(0) }
        if args.contains("--watch-keychron") { KeychronHID.watch(logPath: "/tmp/keychron-watch.log"); exit(0) }
        if args.contains("--ble-keychron") { KeychronHID.bleScan(); exit(0) }
        if args.contains("--probe-keychron-raw") { KeychronHID.probeRaw(); exit(0) }
        #endif
        if !args.contains("--selftest") && !args.contains("--selftest-ci") && !args.contains("--uitest") && !args.contains("--snapshot") { _ = SplitController.shared.tracker }
        if let i = args.firstIndex(of: "--charge") { exit(ChargeCLI.run(Array(args[(i + 1)...]))) }
        #if MO_TESTS
        if args.contains("--selftest-ci") { MOTests.ciSubset = true; exit(MOTests.selftest() ? 0 : 1) }
        if args.contains("--selftest") { exit(MOTests.selftest() ? 0 : 1) }
        #endif
        // 拖拽落区实验：从测试副本直接运行，不能触碰充电助手的注册
        #if MO_TESTS
        let dragSpike = args.firstIndex(of: "--dragspike")
        #else
        let dragSpike: Int? = nil
        #endif
        if !args.contains("--snapshot") && !args.contains("--uitest") && !args.contains("--measure-hold-panel") && dragSpike == nil && HelperCheck.autoRepairAllowed(bundlePath: Bundle.main.bundlePath) { ChargeClient.shared.repairAfterUpdate() }
        #if MO_TESTS
        if let i = dragSpike {
            let path = args.count > i + 1 ? args[i + 1] : NSTemporaryDirectory() + "mo-dragspike.log"
            FileManager.default.createFile(atPath: path, contents: nil)
            let fh = FileHandle(forWritingAtPath: path)
            DragZones.shared.log = { line in
                let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
                fh?.seekToEndOfFile(); fh?.write((f.string(from: Date()) + " " + line + "\n").data(using: .utf8)!)
            }
            DragZones.shared.start()
        }
        #endif
        if dragSpike == nil && UserDefaults.standard.bool(forKey: DragZones.prefKey) && !args.contains("--snapshot") && !args.contains("--uitest") { DragZones.shared.start() }
        if dragSpike == nil && !args.contains("--snapshot") && !args.contains("--uitest") { ZoneTabWatch.shared.start() }
        let size = Layout.defaultSize(for: NSScreen.main)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.contentMinSize = NSSize(width: min(Layout.minSize.width, size.width), height: min(Layout.minSize.height, size.height))
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.title = "Mac 一键优化"
        w.isReleasedWhenClosed = false; w.isRestorable = false; w.center()
        // 毛玻璃：窗口本身透明，由 SwiftUI 里的 NSVisualEffectView 提供材质
        w.isOpaque = false; w.backgroundColor = .clear
        window = w
        let mon = Monitor.shared
        mon.mainWindowVisible = { [weak w] in guard let w else { return false }; return w.isVisible && w.occlusionState.contains(.visible) && !w.isMiniaturized }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { _ in DispatchQueue.main.async { mon.reschedule() } }
        }
        // 窗口关闭后释放界面，避免隐藏的 SwiftUI 视图继续跟着数据刷新
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            DispatchQueue.main.async { w.contentView = NSView(); if UIState.shared.menuBar { NSApp.setActivationPolicy(.accessory) } }
        }
        UIState.shared.openMain = { [weak self] in self?.showMain() }
        mon.onSample = {
            BatteryHistory.shared.record($0)
            BatteryCalibration.shared.handle($0)
            BatteryAlerts.shared.handle($0)
            V19Store.shared.handle($0)
            KeepAwake.shared.handlePower(onAC: $0.onAC || (ChargeClient.shared.st.adapterCut && ChargeClient.shared.st.plugged))
        }
        EnergyTracker.shared.onDrain = { BatteryAlerts.shared.drain($0, $1) }
        #if MO_TESTS
        if args.contains("--snapshot") || args.contains("--uitest") {
            #if MO_TESTS
            MOTests.active = true   // 2.16：先置测试态再建界面，对比度布局标记从第一帧起就在
            #endif
            w.contentView = NSHostingView(rootView: RootView()); MOTests.runUI(args: args, window: w); return
        }
        #endif
        UNUserNotificationCenter.current().delegate = self
        mon.alertsEnabled = V19Store.shared.settings.alertsOn
        mon.start()
        AppTraffic.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in onMainActor { AppTraffic.shared.flush() } }
        DisplayManager.shared.startIfNeeded(); ScreenTime.shared.start(); BTBattery.shared.start()
        StatusBar.shared.setup()
        // 真机性能测量可保持面板打开；采样与日常启动完全相同，测量脚本负责退出。
        if args.contains("--measure-hold-panel") { StatusBar.shared.popover.behavior = .applicationDefined }
        HotKeySlot.installAll()   // 2.17：命令面板 + 音频快捷键统一走 HotKeyCenter 注册
        LaunchRestore.run(keepAwake: KeepAwake.shared, dock: DockMode.shared)
        if BatteryAlerts.shared.settings.energyTracking { EnergyTracker.shared.start() }
        BatteryAlerts.shared.$settings.map(\.energyTracking).removeDuplicates().dropFirst().sink { $0 ? EnergyTracker.shared.start() : EnergyTracker.shared.stop() }.store(in: &subs)
        if args.contains("--background") && UIState.shared.menuBar { NSApp.setActivationPolicy(.accessory) } else { showMain() }
        if args.contains("--open-panel"), let b = StatusBar.shared.item?.button { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { StatusBar.shared.show(from: b) } }
    }
    var subs: Set<AnyCancellable> = []
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let targetPage = Page.notificationPage(response.notification.request.content.userInfo["page"])
        let doneBox = LockedBox(completionHandler)
        onMainActor {
            if let page = targetPage, [Page.monitor, .clean, .battery].contains(page) { Nav.shared.sel = page }
            self.showMain(); doneBox.value()
        }
    }
    func showMain() {
        NSApp.setActivationPolicy(.regular)
        if !(window.contentView is NSHostingView<RootView>) { window.contentView = NSHostingView(rootView: RootView()) }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); Monitor.shared.reschedule()
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showMain(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !UIState.shared.menuBar }
    func applicationWillTerminate(_ n: Notification) { ZoneTabWatch.shared.stop(); DragZones.shared.stop(); AppTraffic.shared.flush(); EnergyTracker.shared.stop(); KeepAwake.shared.stop(); DockMode.shared.stop(); DisplayManager.shared.shutdown(); ScreenTime.shared.stop() }
}

@main
struct MacOptimizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene { Settings { EmptyView() } }
}
