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
    var inspect: (AppProcGroup) -> Void

    static func suggestion(_ s: Snapshot) -> AppProcGroup? {
        guard s.memPressure >= 2 else { return nil }
        return s.procSnap.growthLeader
    }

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
                if let app = Self.suggestion(s) {
                    Button { inspect(app) } label: {
                        Text("\(app.name) 近 \(Int(app.coverageSeconds)) 秒 \(ProcGrowthTracker.formatDelta(app.memDeltaMB)) · 查看进程 ›")
                            .font(DS.sub(.medium)).foregroundColor(accentText).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain).help("在应用排行中查看内存变化")
                    .accessibilityIdentifier("monitor.inspectGrowth")
                } else {
                    Text(Self.reason(s)).font(DS.sub()).foregroundColor(DS.text.secondary).lineLimit(1).truncationMode(.middle)
                }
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
    var activeFocus: MonitorFocus? = nil
    var onSelectFocus: ((MonitorFocus) -> Void)? = nil
    @State private var showApps = false
    var compact = false
    var body: some View {
        let t = MetricTiles(m: m), s = m.s
        let rate = Fmt.rate(s.downBps).split(separator: " ", maxSplits: 1).map(String.init)
        HStack(spacing: DS.cardGap) {
            focusCard(.cpu, id: "monitor.card.cpu", help: "点击按 CPU 占用排查下方进程") { t.cpuTile }
            focusCard(.memory, id: "monitor.card.memory", help: "点击按应用查看内存占用与近 60 秒增长") { t.memoryTile }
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

    @ViewBuilder
    private func focusCard<Content: View>(_ target: MonitorFocus, id: String, help: String, @ViewBuilder content: () -> Content) -> some View {
        if let onSelectFocus {
            let active = activeFocus == target
            Button { onSelectFocus(target) } label: {
                content()
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.r.card, style: .continuous)
                            .strokeBorder(active ? accent : Color.clear, lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityIdentifier(id)
        } else {
            content()
        }
    }
}

enum MonitorFocus: Equatable {
    case cpu
    case memory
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

/// 2.16 N10 + 2.33.0：支持按应用/按进程双视图、列表内筛选、按列排序（CPU / 内存 / 近 60 秒增长）与展开子进程；
/// 选中具体进程后按「进程号 + 启动时间」核验身份并在底栏给出处理动作。
struct MonitorProcesses: View {
    @ObservedObject var m: Monitor
    @ObservedObject var feedback = OperationFeedback.shared
    @Binding var focus: MonitorFocus
    @Binding var viewMode: ProcViewMode
    @Binding var sort: ProcSort
    let destination: PageAnchor?
    @State private var pinnedID: String?
    @State private var scrollTarget = PageAnchor(id: "rank.top", token: 0)
    @State private var showAll: Set<String> = []
    @State private var query = ""
    @State private var expandedApps: Set<String> = []
    @State private var selKey: String?
    @State private var selName = ""
    static let limit = 8
    private static let cpuW: CGFloat = 64
    private static let memW: CGFloat = 64
    private static let deltaW: CGFloat = 119
    private static let actionW: CGFloat = 54

    init(m: Monitor, focus: Binding<MonitorFocus> = .constant(.cpu), viewMode: Binding<ProcViewMode> = .constant(.processes), sort: Binding<ProcSort> = .constant(.cpu), destination: PageAnchor? = nil) {
        self.destination = destination
        self.m = m
        self._focus = focus
        self._viewMode = viewMode
        self._sort = sort
    }

    /// 完整候选进程列表；若测试注入仅填充了 s.top，则平滑回退到 s.top
    private var candidates: [ProcSample] {
        if !m.s.procSnap.processes.isEmpty { return m.s.procSnap.processes }
        return m.s.top.map { p in
            let start = ProcName.startTime(p.id)
            return ProcSample(
                id: p.id,
                startTime: start,
                identityKey: ProcIdentity.key(pid: p.id, start: start),
                name: p.name,
                path: "",
                owner: ProcOwner(name: p.name, bundlePath: nil, kind: .system),
                cpu: p.cpu,
                memMB: p.memMB,
                memDeltaMB: nil,
                coverageSeconds: 0,
                isNewProcess: false,
                mainAppPid: nil
            )
        }
    }

    private var visibleProcesses: [ProcSample] {
        ProcGrowthTracker.filteredProcesses(from: candidates, sort: sort, query: query, limit: Self.limit)
    }

    private var visibleGroups: [AppProcGroup] {
        let groups = m.s.procSnap.apps
        let scoped = pinnedID.map { id in groups.filter { $0.id == id } } ?? groups
        return ProcGrowthTracker.groupedApps(from: scoped, sort: sort, query: query, limit: Self.limit)
    }

    private func visibleChildren(_ group: AppProcGroup) -> [ProcSample] {
        group.visibleChildren(query: query, expanded: expandedApps.contains(group.id), showAll: showAll.contains(group.id))
    }

    private func clearSelection() {
        selKey = nil
        FooterContext.shared.clear(page: .monitor)
    }

    private func resetList() {
        clearSelection()
        pinnedID = nil
        expandedApps.removeAll()
        showAll.removeAll()
        query = ""
        scrollTarget = PageAnchor(id: "rank.top", token: scrollTarget.token + 1)
    }

    private func deltaText(_ delta: Double?, new: Bool, seconds: TimeInterval) -> String {
        let text = ProcGrowthTracker.formatDelta(delta, isNew: new)
        return delta == nil ? text : "\(text) · \(Int(seconds)) 秒"
    }

    /// 当前界面中可被键盘 ↑/↓ 选中的扁平进程序列
    private func selectableProcesses(_ processes: [ProcSample], _ groups: [AppProcGroup]) -> [ProcSample] {
        switch viewMode {
        case .processes:
            return processes
        case .applications:
            var out: [ProcSample] = []
            for g in groups {
                if g.isSingleProcess, let only = g.children.first {
                    out.append(only)
                } else {
                    out.append(contentsOf: visibleChildren(g))
                }
            }
            return out
        }
    }

    private var headerTitle: String {
        let prefix = viewMode == .applications ? "应用排行" : "高占用进程"
        switch sort {
        case .cpu: return "\(prefix) · 按 CPU"
        case .memory: return "\(prefix) · 按内存"
        case .memGrowth: return "\(prefix) · 内存变化"
        }
    }

    private var coverageNote: String {
        let cov = Int(m.s.procSnap.windowCoverage.rounded(.down))
        if m.s.procSnap.processes.isEmpty { return "" }
        if cov < 10 { return "内存基线采集中（\(cov) 秒）" }
        return "近 \(min(60, cov)) 秒 · 驻留内存估算"
    }

    var body: some View {
        let processes = viewMode == .processes ? visibleProcesses : []
        let groups = viewMode == .applications ? visibleGroups : []
        let keys = selectableProcesses(processes, groups).map(\.identityKey)
        VStack(alignment: .leading, spacing: 6) {
            // 顶栏：标题 + 采样窗口说明 + 列表内筛选 + 按应用/按进程切换
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(headerTitle).font(DS.sub(.semibold)).foregroundColor(.primary)
                    if !coverageNote.isEmpty {
                        Text(coverageNote).font(DS.cap()).foregroundColor(DS.text.secondary)
                    }
                }
                Spacer(minLength: 6)
                if pinnedID != nil {
                    Button("查看全部") { resetList() }.buttonStyle(PillButton(filled: false))
                        .accessibilityIdentifier("monitor.showAllApps")
                }
                // 列表内实时筛选
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(DS.cap()).foregroundColor(DS.text.secondary)
                    TextField("筛选名称或 PID", text: $query)
                        .textFieldStyle(.plain)
                        .font(DS.cap())
                        .frame(width: 120)
                        .accessibilityIdentifier("monitor.proc.search")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(DS.cap()).foregroundColor(DS.text.secondary)
                        }.buttonStyle(.plain).help("清除筛选")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).fill(Color.primary.opacity(0.05)))

                // 视图切换：按应用 / 按进程
                HStack(spacing: 2) {
                    ForEach(ProcViewMode.allCases, id: \.self) { mode in
                        let on = viewMode == mode
                        Button {
                            viewMode = mode
                            pinnedID = nil; clearSelection()
                        } label: {
                            Text(mode.title)
                                .font(DS.cap(on ? .semibold : .regular))
                                .foregroundColor(on ? DS.text.onSelection : DS.text.secondary)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                                    .fill(on ? AnyShapeStyle(DS.selectionFill) : AnyShapeStyle(Color.clear)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("monitor.proc.mode.\(mode.rawValue)")
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: DS.r.control + 2, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
            .padding(.horizontal, 6).padding(.top, 2).id("rank.top")

            // 列头（可点击排序）
            HStack(spacing: 8) {
                Text(viewMode == .applications ? "应用（点击展开子进程）" : "进程")
                    .font(DS.cap(.semibold)).foregroundColor(DS.text.secondary)
                Spacer(minLength: 4)
                sortHeader(.cpu, width: Self.cpuW)
                sortHeader(.memory, width: Self.memW)
                sortHeader(.memGrowth, width: Self.deltaW)
                Color.clear.frame(width: Self.actionW, height: 1)
            }
            .padding(.horizontal, 6).padding(.top, 2)

            // 内容区
            if candidates.isEmpty {
                StateLine(kind: .loading, text: "正在统计进程占用", id: "proc.state").padding(4)
            } else if viewMode == .processes {
                if processes.isEmpty {
                    Text("没有匹配「\(query)」的进程").font(DS.sub()).foregroundColor(DS.text.secondary).padding(8)
                } else {
                    ForEach(Array(processes.enumerated()), id: \.element.identityKey) { i, p in
                        processRow(p, index: i, indented: false)
                    }
                }
            } else {
                if groups.isEmpty {
                    Text(pinnedID == nil ? "没有匹配「\(query)」的应用" : "此应用已不在当前采样中")
                        .font(DS.sub()).foregroundColor(DS.text.secondary).padding(8)
                } else {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                        appGroupRows(g, index: i)
                    }
                }
            }

            if !feedback.note.isEmpty {
                Text(feedback.note).font(DS.cap()).foregroundColor(DS.text.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(4)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading).card()
        .accessibilityElement(children: .contain).accessibilityIdentifier("monitor.procs")
        .background {
            if scrollTarget.token > 0 {
                Color.clear.pageScrollTo(scrollTarget.id, token: scrollTarget.token)
            }
        }
        .onChange(of: destination) { target in
            resetList()
            if let target, !target.id.isEmpty {
                pinnedID = target.id
                expandedApps.insert(target.id)
            }
        }
        .onChange(of: query) { value in
            if !value.isEmpty { pinnedID = nil }
            clearSelection()
            if !value.isEmpty { showAll.removeAll() }
            scrollTarget = PageAnchor(id: "rank.top", token: scrollTarget.token + 1)
        }
        .onChange(of: keys) { now in
            // 列表刷新后，选中的进程不在了（退出或掉出可见列表），清除选择并说明；不把选择转给同一行的另一个进程
            if let k = selKey, !now.contains(k) {
                selKey = nil
                FooterContext.shared.clear(page: .monitor, note: "「\(selName)」已不在当前列表中，已取消选择")
            }
        }
        .onAppear {
            if let target = destination, !target.id.isEmpty {
                pinnedID = target.id
                expandedApps.insert(target.id)
            }
            Shell.shared.listHandler = { e in
                let curList = selectableProcesses(viewMode == .processes ? visibleProcesses : [],
                                                  viewMode == .applications ? visibleGroups : [])
                let ks = curList.map(\.identityKey)
                let cur = selKey.flatMap { ks.firstIndex(of: $0) }
                if e.keyCode != Key.escape, !query.isEmpty, e.window?.firstResponder is NSTextView { return false }
                switch e.keyCode {
                case Key.down:
                    guard !ks.isEmpty else { return false }
                    select(curList[min((cur ?? -1) + 1, ks.count - 1)], reveal: true); return true
                case Key.up:
                    guard !ks.isEmpty else { return false }
                    select(curList[max((cur ?? 1) - 1, 0)], reveal: true); return true
                case Key.enter, Key.keypadEnter:
                    guard cur != nil, !(e.window?.firstResponder is NSTextView) else { return false }
                    FooterContext.shared.runPrimary(.monitor); return true
                case Key.escape:
                    if selKey != nil {
                        selKey = nil; FooterContext.shared.clear(page: .monitor); return true
                    }
                    if pinnedID != nil { resetList(); return true }
                    if !query.isEmpty { query = ""; return true }
                    if !expandedApps.isEmpty { resetList(); return true }
                    if focus != .cpu || sort != .cpu {
                        focus = .cpu; sort = .cpu; viewMode = .processes; return true
                    }
                    return false
                default: return false
                }
            }
        }
        .onDisappear { Shell.shared.listHandler = nil; selKey = nil; FooterContext.shared.clear(page: .monitor) }
    }

    private func sortHeader(_ col: ProcSort, width: CGFloat) -> some View {
        let on = sort == col
        return Button {
            sort = col
            focus = (col == .cpu) ? .cpu : .memory
        } label: {
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                Text(col.title + (on ? " ↓" : ""))
                    .font(DS.cap(on ? .semibold : .regular))
                    .foregroundColor(on ? accentText : DS.text.secondary)
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("monitor.proc.sort.\(col.rawValue)")
    }

    @ViewBuilder
    private func appGroupRows(_ g: AppProcGroup, index: Int) -> some View {
        let shown = visibleChildren(g)
        let filteringChildren = !g.matchingChildren(query).isEmpty
        let isExpanded = !shown.isEmpty
        let single = g.isSingleProcess ? g.children.first : nil
        let isSelected = single.map { $0.identityKey == selKey } ?? false
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if !g.isSingleProcess {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(DS.cap(.semibold))
                        .foregroundColor(DS.text.secondary)
                        .frame(width: 12)
                } else {
                    Color.clear.frame(width: 12, height: 1)
                }
                if let ic = IconCache.icon(g.iconPid) {
                    Image(nsImage: ic).resizable().frame(width: 16, height: 16)
                } else {
                    IconBadge(symbol: "app.dashed", tint: Color(nsColor: .secondaryLabelColor), size: DS.Icon.nav, selected: isSelected)
                }
                Text(g.name).font(DS.sub(.medium)).lineLimit(1)
                    .foregroundColor(isSelected ? DS.text.onSelection : .primary)
                if g.processCount > 1 {
                    Text("\(g.processCount) 进程")
                        .font(DS.cap())
                        .foregroundColor(DS.text.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
                Spacer(minLength: 4)
                Text(String(format: "%.1f%%", g.cpu)).font(DS.num(12, .medium))
                    .foregroundColor(isSelected ? DS.text.onSelection : DS.text.tone(ProcessCPU.color(g.cpu)))
                    .frame(width: Self.cpuW, alignment: .trailing)
                Text(Fmt.mem(g.memMB)).font(DS.num(12, .regular))
                    .foregroundColor(isSelected ? DS.text.onSelectionSecondary : DS.text.secondary)
                    .frame(width: Self.memW, alignment: .trailing)
                Text(deltaText(g.memDeltaMB, new: g.hasNewProcess, seconds: g.coverageSeconds))
                    .font(DS.num(12, g.memDeltaMB != nil ? .medium : .regular)).lineLimit(1)
                    .foregroundColor(isSelected ? DS.text.onSelectionSecondary : DS.text.tone(ProcGrowthTracker.deltaColor(g.memDeltaMB)))
                    .frame(width: Self.deltaW, alignment: .trailing)
                // 聚合行默认只查看/展开，避免误退整个应用；独立单进程保留操作提示
                Group {
                    if let p = single, let t = ProcActions.fix(for: p.procInfo).short {
                        actionBadge(t, selected: isSelected)
                    } else if !g.isSingleProcess {
                        Text(filteringChildren ? "匹配" : (isExpanded ? "收起" : "展开")).font(DS.cap()).foregroundColor(DS.text.secondary)
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }.frame(width: Self.actionW, alignment: .trailing)
            }
            .padding(.horizontal, 6).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                .fill(isSelected ? AnyShapeStyle(DS.selectionFill) : AnyShapeStyle(Color.clear)))
            .contentShape(Rectangle())
            .onTapGesture {
                if let p = single {
                    select(p)
                } else {
                    clearSelection()
                    if filteringChildren { query = ""; expandedApps.insert(g.id); showAll.insert(g.id) }
                    else if isExpanded { expandedApps.remove(g.id); showAll.remove(g.id) }
                    else { expandedApps.insert(g.id) }
                }
            }
            .accessibilityIdentifier("proc.row.\(index)")

            if g.membersChanged && (isExpanded || g.isSingleProcess) {
                Text("进程有增减，应用变化包含新出现和已退出的进程。")
                    .font(DS.cap()).foregroundColor(DS.text.secondary).padding(.leading, 26)
            }
            if isExpanded {
                ForEach(Array(shown.enumerated()), id: \.element.identityKey) { ci, child in
                    processRow(child, index: ci, indented: true)
                }
                if !filteringChildren && g.processCount > 8 {
                    Button(showAll.contains(g.id) ? "只看前 8 项" : "查看其余 \(g.processCount - shown.count) 项") {
                        if showAll.contains(g.id) { showAll.remove(g.id) } else { showAll.insert(g.id) }
                    }
                    .font(DS.sub()).buttonStyle(.plain).foregroundColor(accentText).padding(.leading, 28)
                    .accessibilityIdentifier("monitor.children.more.\(index)")
                }
            }
        }
        .id(single?.identityKey ?? g.id)
    }

    private func processRow(_ p: ProcSample, index: Int, indented: Bool) -> some View {
        let on = selKey == p.identityKey
        return HStack(spacing: 8) {
            if indented {
                Color.clear.frame(width: 22, height: 1)
            } else {
                if let ic = IconCache.icon(p.id) {
                    Image(nsImage: ic).resizable().frame(width: 16, height: 16)
                } else {
                    IconBadge(symbol: "app.dashed", tint: Color(nsColor: .secondaryLabelColor), size: DS.Icon.nav, selected: on)
                }
            }
            Text(p.name).font(DS.sub()).lineLimit(1)
                .foregroundColor(on ? DS.text.onSelection : .primary)
                .contrastTarget(on ? "proc.name.selected" : "proc.name")
            if indented {
                Text("\(p.roleLabel) · PID \(String(p.id))")
                    .font(DS.cap())
                    .foregroundColor(on ? DS.text.onSelectionSecondary : DS.text.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(String(format: "%.1f%%", p.cpu)).font(DS.num(12, .medium))
                .foregroundColor(on ? DS.text.onSelection : DS.text.tone(ProcessCPU.color(p.cpu)))
                .frame(width: Self.cpuW, alignment: .trailing)
            Text(Fmt.mem(p.memMB)).font(DS.num(12, .regular))
                .foregroundColor(on ? DS.text.onSelectionSecondary : DS.text.secondary)
                .frame(width: Self.memW, alignment: .trailing)
            Text(deltaText(p.memDeltaMB, new: p.isNewProcess, seconds: p.coverageSeconds))
                .font(DS.num(12, p.memDeltaMB != nil ? .medium : .regular)).lineLimit(1)
                .foregroundColor(on ? DS.text.onSelectionSecondary : DS.text.tone(ProcGrowthTracker.deltaColor(p.memDeltaMB)))
                .frame(width: Self.deltaW, alignment: .trailing)
            Group {
                if let t = ProcActions.fix(for: p.procInfo).short {
                    actionBadge(t, selected: on)
                } else {
                    Color.clear.frame(height: 1)
                }
            }.frame(width: ProcList.actionWidth, alignment: .trailing)
        }
        .padding(.horizontal, 6).frame(height: indented ? 26 : 28)
        .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
            .fill(on ? AnyShapeStyle(DS.selectionFill) : AnyShapeStyle(indented ? Color.primary.opacity(0.025) : Color.clear)))
        .contentShape(Rectangle())
        .onTapGesture { select(p) }
        .id(p.identityKey)
        .accessibilityIdentifier(indented ? "proc.child.\(p.id)" : "proc.row.\(index)")
    }

    private func actionBadge(_ title: String, selected: Bool) -> some View {
        Text(title).font(DS.cap()).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .foregroundColor(selected ? DS.text.onSelection : DS.text.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                .fill(selected ? Color.white.opacity(0.18) : Color.primary.opacity(0.05)))
    }

    private func select(_ p: ProcSample, reveal: Bool = false) {
        if reveal { scrollTarget = PageAnchor(id: p.identityKey, token: scrollTarget.token + 1) }
        let key = p.identityKey
        selKey = key; selName = p.name
        let info = p.procInfo
        let fix = ProcActions.fix(for: info)
        let primary = fix.title.map { t in CmdAction(title: t, short: fix.short, destructive: true, run: { FixRunner.perform(fix) }) }
        FooterContext.shared.set(FooterObject(page: .monitor, id: key, name: p.name, type: "进程 · PID \(p.id)", primary: primary, more: [
            CmdAction(title: "复制进程名", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.name, forType: .string) }),
            CmdAction(title: "复制 PID \(p.id)", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(p.id)", forType: .string) }),
        ], verify: { ProcIdentity.check(key, pid: p.id, name: p.name) }))
    }
}

