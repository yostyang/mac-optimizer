// 2.13 菜单栏面板快捷操作偏好与实时监控新结构（从 Split/V213.swift 拆出）。
import AppKit
import SwiftUI

// MARK: - 菜单栏面板偏好
/// 面板快捷操作（默认 4 个，可在面板「编辑」或设置页增减）与进程列表展开状态
@MainActor
final class PanelPrefs: ObservableObject {
    static let defaultIDs = ["act.mic", "act.awake", "act.charge", "act.dock"]   // 与 known 同序
    static let idsKey = "panel.quickActions", procKey = "panel.procExpanded"
    /// 测试进程不读写用户的真实偏好：用独立的临时域，截图与黄金图始终是默认配置
    static let shared: PanelPrefs = {
        let args = CommandLine.arguments
        if args.contains("--selftest") || args.contains("--uitest") || args.contains("--snapshot") {
            let name = "mo.test.panelprefs.\(getpid())"
            let d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name)
            return PanelPrefs(d)
        }
        return PanelPrefs(.standard)
    }()
    let d: UserDefaults
    @Published private(set) var ids: [String]
    @Published var procExpanded: Bool { didSet { d.set(procExpanded, forKey: Self.procKey) } }
    init(_ d: UserDefaults) {
        self.d = d
        ids = Self.sanitize(d.stringArray(forKey: Self.idsKey))
        // 从未手动操作过时默认展开；用户收起或展开后写入此键并记住
        procExpanded = d.object(forKey: Self.procKey) as? Bool ?? true
    }
    static var known: [String] { ["act.shot", "act.mic", "act.awake", "act.clean", "act.charge", "act.dock"] }
    /// 只保留认识的操作，按固定顺序；读不到或为空时回到默认 4 个
    static func sanitize(_ raw: [String]?) -> [String] {
        guard let raw else { return defaultIDs }
        let picked = known.filter { raw.contains($0) }
        return picked.isEmpty ? defaultIDs : picked
    }
    func contains(_ id: String) -> Bool { ids.contains(id) }
    /// 至少保留 1 个；返回是否生效
    @discardableResult func set(_ id: String, on: Bool) -> Bool {
        var next = Set(ids)
        if on { next.insert(id) } else { next.remove(id) }
        guard !next.isEmpty else { return false }
        ids = Self.known.filter { next.contains($0) }
        d.set(ids, forKey: Self.idsKey)
        return true
    }
    func resetDefaults() { ids = Self.defaultIDs; d.removeObject(forKey: Self.idsKey) }
    func selectedActions() -> [QuickAction] { QuickActionList.all().filter { ids.contains($0.id) } }
}

/// 快捷操作编辑菜单：面板和设置页共用
struct QuickActionEditMenu<L: View>: View {
    @ObservedObject var prefs = PanelPrefs.shared
    @ViewBuilder var label: L
    var body: some View {
        Menu {
            ForEach(QuickActionList.all()) { a in
                Toggle(a.title, isOn: Binding(get: { prefs.contains(a.id) }, set: { prefs.set(a.id, on: $0) }))
            }
            Divider()
            Button("恢复默认 4 项") { prefs.resetDefaults() }
        } label: { label }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("选择面板里显示的快捷操作（至少 1 个）")
    }
}


// MARK: - 实时监控（结论 → 四项核心读数 → 高占用进程；GPU / 温度 / 风扇在详情）
struct MonitorVerdict: View {
    let s: Snapshot
    static func reason(_ s: Snapshot) -> String {
        guard s.uptime > 0 else { return "首次读数约 2 秒" }
        var parts: [String] = []
        if let top = s.top.max(by: { $0.cpu < $1.cpu }), top.cpu >= 50 { parts.append("主要占用：\(top.name) \(String(format: "%.0f%%", top.cpu))") }
        if s.memPressure >= 2 { parts.append("内存压力" + Fmt.pressure(s.memPressure).0) }
        if s.diskTotalGB > 0, s.diskUsedFraction >= 0.9 { parts.append(String(format: "磁盘仅剩 %.0f GB", s.diskFreeGB)) }
        if parts.isEmpty { parts.append(String(format: "CPU %.0f%% · 内存压力", s.cpu) + Fmt.pressure(s.memPressure).0) }
        return parts.joined(separator: " · ")
    }
    var body: some View {
        let sampled = s.uptime > 0, v = PanelContent.verdict(s.health.score)
        HStack(spacing: 12) {
            if sampled {
                ScoreRing(score: s.health.score, size: 38).accessibilityHidden(true)
            } else {
                Image(systemName: "hourglass").font(.system(size: 18, weight: .semibold))   // 图标
                    .foregroundColor(DS.text.secondary).frame(width: 38).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(sampled ? v.word : "等待采样").font(DS.title()).foregroundColor(sampled ? DS.text.tone(v.tint) : DS.text.secondary).contrastTarget("page.title", .largeText)
                    Text(sampled ? s.health.status : "").font(DS.body(.medium)).lineLimit(1)
                }
                Text(Self.reason(s)).font(DS.sub()).foregroundColor(DS.text.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if sampled {
                Text("健康分 \(s.health.score)").font(DS.sub(.medium)).foregroundColor(DS.text.secondary)
                Button("立即刷新") { Monitor.shared.sampleNow() }
                    .buttonStyle(PillButton(filled: false))
                    .accessibilityIdentifier("monitor.refresh")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).card()
        .accessibilityElement(children: .contain).accessibilityIdentifier("monitor.verdict")
    }
}

struct CoreReadings: View {
    @ObservedObject var m: Monitor
    @State private var showApps = false
    var compact = false
    var body: some View {
        let t = MetricTiles(m: m), s = m.s
        let rate = Fmt.rate(s.downBps).split(separator: " ", maxSplits: 1).map(String.init)
        HStack(spacing: DS.cardGap) {
            t.cpuTile
            t.memoryTile
            t.diskTile
            Button { showApps = true } label: {
                MetricTile(title: "网络", symbol: "arrow.down", tint: DS.metric.network,
                           value: s.netIface.isEmpty ? nil : rate.first, unit: rate.count > 1 ? rate[1] + " ↓" : "", note: s.netKind,
                           series: s.netIface.isEmpty ? [] : m.downHist,
                           stats: [MetricStat("上行", Fmt.rate(s.upBps) + " ↑"),
                                   MetricStat("接口 / 代理", s.netIface + " · " + (s.proxy.isEmpty ? "—" : s.proxy))],
                           unavailableReason: "当前没有可用网络接口")
            }.buttonStyle(.plain).help("查看正在联网的应用").accessibilityIdentifier("net.rates")
                .popover(isPresented: $showApps, arrowEdge: .bottom) { AppTrafficPopover() }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("monitor.metrics")
    }
}

struct MonitorDetails: View {
    @ObservedObject var m: Monitor
    var body: some View {
        let t = MetricTiles(m: m), s = m.s
        VStack(alignment: .leading, spacing: DS.cardGap) {
            Text("详情").font(DS.sub(.semibold)).foregroundColor(DS.text.secondary).padding(.top, 4)
            Grid(horizontalSpacing: DS.cardGap, verticalSpacing: DS.cardGap) {
                GridRow {
                    t.gpuTile
                    MetricTile(title: "温度", symbol: "thermometer.medium", tint: DS.metric.cpu,
                               value: s.cpuTemp.map { String(format: "%.0f", $0) }, unit: "°C", note: "CPU 均温",
                               stats: [MetricStat("GPU 均温", s.gpuTemp.map { String(format: "%.0f°C", $0) } ?? Fmt.dash),
                                       MetricStat("电池", s.batteryTemp.map { String(format: "%.0f°C", $0) } ?? Fmt.dash)],
                               unavailableReason: "未识别到温度传感器",
                               valueColor: (s.cpuTemp ?? 0) >= 90 ? bad : ((s.cpuTemp ?? 0) >= 75 ? warn : .primary))
                    t.fanTile
                }
                GridRow { t.batteryTile; t.systemTile; t.topTile }
            }
            KPIStrip(items: [MetricStat("芯片", s.chip + " · \(s.ramGB) GiB"),
                             MetricStat("系统", s.osVersion), MetricStat("开机", Fmt.uptime(s.uptime)),
                             MetricStat("网络", s.netKind + " · " + s.proxy)])
            Footnote(text: "前台每 \(Int(Monitor.detailInterval)) 秒刷新，后台每 \(Int(Monitor.lightInterval)) 秒采样；磁盘为十进制 GB，内存为二进制 GiB。温度为已识别传感器均温；高占用为当前采样，不代表历史峰值。")
        }.accessibilityElement(children: .contain).accessibilityIdentifier("monitor.details")
    }
}

/// 2.16 N10：主窗口进程列表可选中；选中项按「进程号 + 启动时间」记住，底栏给出它的处理动作
struct MonitorProcesses: View {
    @ObservedObject var m: Monitor
    @State private var selKey: String?
    @State private var selName = ""
    static let limit = 8
    var list: [ProcInfo] { Array(m.s.top.prefix(Self.limit)) }
    var body: some View {
        let keys = list.map { ProcIdentity.key($0) }
        ProcList(m: m, limit: Self.limit, selection: selKey.flatMap { keys.firstIndex(of: $0) }, onSelect: { i in select(i) })
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).card()
            .accessibilityElement(children: .contain).accessibilityIdentifier("monitor.procs")
            .onChange(of: keys) { now in
                // 列表刷新后，选中的进程不在了（退出或掉出前 8），清除选择并说明；不把选择转给同一行的另一个进程
                if let k = selKey, !now.contains(k) { selKey = nil; FooterContext.shared.clear(page: .monitor, note: "「\(selName)」已不在高占用列表中，已取消选择") }
            }
            .onAppear {
                Shell.shared.listHandler = { e in
                    let ks = list.map { ProcIdentity.key($0) }
                    guard !ks.isEmpty else { return false }
                    let cur = selKey.flatMap { ks.firstIndex(of: $0) }
                    switch e.keyCode {
                    case Key.down: select(min((cur ?? -1) + 1, ks.count - 1)); return true
                    case Key.up: select(max((cur ?? 1) - 1, 0)); return true
                    case Key.enter, Key.keypadEnter:
                        guard cur != nil else { return false }
                        FooterContext.shared.runPrimary(.monitor); return true
                    case Key.escape:
                        guard selKey != nil else { return false }
                        selKey = nil; FooterContext.shared.clear(page: .monitor); return true
                    default: return false
                    }
                }
            }
            .onDisappear { Shell.shared.listHandler = nil; selKey = nil; FooterContext.shared.clear(page: .monitor) }
    }
    func select(_ i: Int) {
        guard list.indices.contains(i) else { return }
        let p = list[i], key = ProcIdentity.key(p)
        selKey = key; selName = p.name
        let fix = ProcActions.fix(for: p)
        let primary = fix.title.map { t in CmdAction(title: t, short: fix.short, destructive: true, run: { FixRunner.perform(fix) }) }
        FooterContext.shared.set(FooterObject(page: .monitor, id: key, name: p.name, type: "进程 · PID \(p.id)", primary: primary, more: [
            CmdAction(title: "复制进程名", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.name, forType: .string) }),
            CmdAction(title: "复制 PID \(p.id)", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(p.id)", forType: .string) }),
        ], verify: { ProcIdentity.check(key, pid: p.id, name: p.name) }))
    }
}

