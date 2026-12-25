// v2.5 主窗口外壳：顶部搜索、浅色侧栏、底部操作栏、⌘K 操作面板、键盘操作、全局命令面板
// 交互模式参考 Raycast（列表 / ⌘K / 快捷键提示都是 macOS 上的通行做法），品牌与配色仍是自己的。
import SwiftUI
import AppKit
import Carbon.HIToolbox
import ServiceManagement

// MARK: - 页面清单
struct NavPage: Identifiable, Equatable {
    let id: Page; let icon: String; let title: String; let sub: String; let group: String
}

/// 侧栏分组（2.13）：按任务分——看状态、日常控制、整理与恢复；不常用的放进「全部工具」。搜索仍能直达每一页。
let navGroups = ["状态", "日常控制", "整理与恢复", "全部工具", "设置"]

let navPages: [NavPage] = [
    NavPage(id: .overview, icon: "square.grid.2x2", title: "概览", sub: "卡不卡、为什么、怎么处理", group: "状态"),
    NavPage(id: .monitor, icon: "waveform.path.ecg", title: "实时监控", sub: "CPU、内存、磁盘、网络", group: "状态"),
    NavPage(id: .battery, icon: "bolt.batteryblock", title: "电池", sub: "健康、耗电与充电上限", group: "状态"),
    NavPage(id: .display, icon: "display", title: "显示器", sub: "亮度、场景与分辨率", group: "日常控制"),
    NavPage(id: .network, icon: "wifi", title: "网络诊断", sub: "延迟、DNS 与测速", group: "日常控制"),
    NavPage(id: .split, icon: "rectangle.split.3x1", title: "桌面分区", sub: "每块屏幕的窗口分区模板", group: "日常控制"),
    NavPage(id: .clean, icon: "trash", title: "清理预览", sub: "先扫描、勾选，再进废纸篓", group: "整理与恢复"),
    NavPage(id: .tool(.startup), icon: "power", title: "开机启动", sub: "关掉不需要的开机自启", group: "整理与恢复"),
    NavPage(id: .changes, icon: "clock.arrow.circlepath", title: "改动与提醒", sub: "DNS、清理记录与异常提醒", group: "整理与恢复"),
    NavPage(id: .tool(.resources), icon: "chart.bar", title: "资源排行", sub: "按内存列出前 15 个普通应用，数据与实时监控同步", group: "全部工具"),
    NavPage(id: .tool(.browsers), icon: "safari", title: "浏览器", sub: "同时开太多浏览器会拖慢系统", group: "全部工具"),
    NavPage(id: .tool(.spotlight), icon: "magnifyingglass", title: "Spotlight", sub: "索引卡住时一键重启", group: "全部工具"),
    NavPage(id: .tool(.virtualMachines), icon: "cube", title: "虚拟机", sub: "Claude 等应用的后台虚拟机", group: "全部工具"),
    NavPage(id: .tool(.vpn), icon: "lock.shield", title: "网络与 VPN", sub: "多个 VPN 同时运行会互相冲突", group: "全部工具"),
    NavPage(id: .tool(.displayPerformance), icon: "slider.horizontal.3", title: "显示性能", sub: "减轻大屏幕的渲染负担", group: "全部工具"),
    NavPage(id: .settings, icon: "gearshape", title: "设置", sub: "全局快捷键、菜单栏与启动", group: "设置"),
]

/// 工具页沿用旧结构（Loaders 按 id 取行）
struct Feature: Identifiable { let id: ToolKind; let icon: String; let title: String; let sub: String }
let features: [Feature] = navPages.compactMap { item in
    guard case .tool(let kind) = item.id else { return nil }
    return Feature(id: kind, icon: item.icon, title: item.title, sub: item.sub)
}

func pageTitle(_ id: Page) -> String { navPages.first { $0.id == id }?.title ?? "Mac 一键优化" }

// MARK: - 快捷操作清单（面板与搜索共用一份）
struct QuickAction: Identifiable {
    let id: String; let symbol: String; let title: String; let hint: String
    let isOn: () -> Bool
    let stateLabel: () -> String
    let run: () -> Void
}

@MainActor
enum QuickActionList {
    static func all() -> [QuickAction] {
        let ui = UIState.shared, ka = KeepAwake.shared, cc = ChargeClient.shared, dock = DockMode.shared
        return [
            QuickAction(id: "act.shot", symbol: "camera.viewfinder", title: "截图", hint: "⇧⌘4",
                        isOn: { false }, stateLabel: { "" }, run: { Actions.screenshot() }),
            QuickAction(id: "act.mic", symbol: ui.micMuted ? "mic.slash.fill" : "mic.fill", title: "麦克风",
                        hint: "静音", isOn: { ui.micMuted },
                        stateLabel: { ui.micMuted ? "已静音" : "正常" },
                        run: { if Mic.setMuted(!Mic.muted) { ui.micMuted = Mic.muted } }),
            QuickAction(id: "act.awake", symbol: ka.on ? "sun.max.fill" : "sun.max", title: "常亮",
                        hint: ka.pausedOnBattery ? "拔电已暂停" : "防止息屏", isOn: { ka.on },
                        stateLabel: { ka.on ? "已开启" : (ka.pausedOnBattery ? "已暂停（电池）" : "关闭") }, run: { ka.toggle() }),
            QuickAction(id: "act.clean", symbol: "sparkles", title: "擦屏", hint: "Esc 退出",
                        isOn: { false }, stateLabel: { "" }, run: { Overlay.cleanScreen() }),
            QuickAction(id: "act.charge", symbol: "battery.75", title: "充电上限",
                        hint: cc.phase == .ready ? "\(cc.st.settings.limit)%" : "需安装助手",
                        isOn: { cc.phase == .ready && cc.st.settings.enabled },
                        stateLabel: { cc.phase == .ready ? (cc.st.settings.enabled ? "上限 \(cc.st.settings.limit)%" : "关闭") : "未安装" },
                        run: {
                            if cc.phase == .ready { cc.setLimit(cc.st.settings.limit, enabled: !cc.st.settings.enabled) }
                            else { Nav.shared.sel = .battery; StatusBar.shared.popover.performClose(nil); UIState.shared.openMain() }
                        }),
            QuickAction(id: "act.dock", symbol: dock.active ? "powerplug.fill" : "powerplug", title: "接显示器",
                        hint: "息屏不断网", isOn: { dock.enabled },
                        stateLabel: { dock.status }, run: { dock.setEnabled(!dock.enabled) }),
        ]
    }
}

// MARK: - 命令项
/// 不依赖 `ps` 的进程枚举：libproc 只读接口，任何环境下都能列出本用户可见的进程
enum ProcScan {
    struct Item { let pid: Int32; let name: String; let path: String; let memMB: Double }
    static func all() -> [Item] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return pids.prefix(Int(max(0, got))).compactMap { pid in
            guard pid > 0 else { return nil }
            var pathBuf = [CChar](repeating: 0, count: 1024)
            guard proc_pidpath(pid, &pathBuf, 1024) > 0 else { return nil }
            let path = String(cString: pathBuf)
            guard !path.isEmpty else { return nil }
            var nameBuf = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuf, 256)
            var name = String(cString: nameBuf)
            if name.isEmpty { name = (path as NSString).lastPathComponent }
            var ti = proc_taskinfo()
            let ok = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size)) == Int32(MemoryLayout<proc_taskinfo>.size)
            return Item(pid: pid, name: name, path: path, memMB: ok ? Double(ti.pti_resident_size) / 1_048_576 : 0)
        }
    }
}

struct CmdAction: Identifiable {
    let id = UUID()
    let title: String
    var short: String? = nil      // 列表行右侧的短标签
    var hint: String? = nil
    var destructive = false
    var group: String? = nil      // ⌘K 列表里的分组标题（2.13）
    let run: () -> Void
}

struct CmdItem: Identifiable {
    enum Kind: String { case page = "页面", action = "操作", process = "进程" }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let symbol: String
    var icon: NSImage? = nil
    var tint: Color = accent
    var actions: [CmdAction] = []
    var primary: CmdAction? { actions.first }
}

@MainActor
enum CmdIndex {
    static func pages(_ q: String) -> [CmdItem] {
        navPages.filter { matches(q, $0.title + " " + $0.sub + " " + $0.group) }.map { p in
            CmdItem(id: "page.\(p.id.storageKey)", kind: .page, title: p.title, subtitle: p.sub, symbol: p.icon,
                    actions: [CmdAction(title: "打开「\(p.title)」", short: "打开", hint: "↵", run: { open(p.id) })])
        }
    }

    static func actions(_ q: String) -> [CmdItem] {
        var out: [CmdItem] = []
        for a in QuickActionList.all() where matches(q, a.title + " " + a.hint + " " + a.stateLabel()) {
            out.append(CmdItem(id: "action.\(a.id)", kind: .action, title: a.title,
                               subtitle: a.stateLabel().isEmpty ? a.hint : a.stateLabel(),
                               symbol: a.symbol, tint: a.isOn() ? good : accent,
                               actions: [CmdAction(title: a.title, hint: "↵", run: a.run)]))
        }
        if matches(q, "体检 一键体检 扫描 检查 卡不卡") {
            out.append(CmdItem(id: "action.checkup", kind: .action, title: "一键体检", subtitle: "重新分析卡顿原因",
                               symbol: "waveform.path.ecg",
                               actions: [CmdAction(title: "开始体检", hint: "↵", run: {
                                   Nav.shared.sel = .overview; UIState.shared.openMain()
                                   DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Shell.shared.model?.scan() }
                               })]))
        }
        out += SplitController.commands(q)
        out += WorkController.shared.commandItems(q)
        out += WorkSceneStore.shared.commandItems(q)
        #if ENABLE_SPLIT_NET
        if matches(q, "分流 优化 国内直连 海外加速 split-net hosts 阿里DNS") {
            out.append(CmdItem(id: "action.splitnet", kind: .action, title: "国内直连与海外加速（分流优化）",
                               subtitle: "一键配置国内直连路由、阿里 DNS 与防污染 Hosts",
                               symbol: "bolt.shield",
                               actions: [CmdAction(title: "打开分流优化", hint: "↵", run: {
                                   Nav.shared.netTab = 3; open(.network)
                               })]))
        }
        #endif
        if matches(q, "战报 分享 截图 卡片 report share") {
            out.append(CmdItem(id: "action.shareReport", kind: .action, title: L.text("生成优化战报图（复制到剪贴板）", "Copy Optimization Report Card"),
                               subtitle: L.text("渲染真实释放内存与健康分卡片，一键粘贴分享", "Render shareable dark card to clipboard"),
                               symbol: "photo.on.rectangle.angled",
                               actions: [CmdAction(title: L.text("复制战报图", "Copy Card"), hint: "↵", run: {
                                   _ = ReportCardRenderer.copyToPasteboard(OptimizationReport.fromStats())
                               })]))
        }
        if matches(q, "激活 授权 许可证 pro license upgrade 购买") {
            out.append(CmdItem(id: "action.license", kind: .action, title: L.text("Pro 授权与激活", "Pro License & Upgrade"),
                               subtitle: L.text("输入单品 / 全家桶激活码或查看 Pro 权益对比", "Activate single-app or Yost Suite key"),
                               symbol: "key.fill",
                               actions: [CmdAction(title: L.text("打开授权窗口", "Open License"), hint: "↵", run: {
                                   UIState.shared.openMain()
                                   LicenseManager.shared.openPaywall()
                               })]))
        }
        if matches(q, "设置 快捷键 全局 热键") {
            out.append(CmdItem(id: "action.settings", kind: .action, title: "设置", subtitle: "全局快捷键、菜单栏与启动",
                               symbol: "gearshape", actions: [CmdAction(title: "打开设置", hint: "↵", run: { open(.settings) })]))
        }
        return out
    }

    static func processes(_ q: String) -> [CmdItem] {
        let key = q.lowercased()
        let me = getpid()
        let snapMatches = Monitor.shared.s.procSnap.processes
            .filter { $0.name.lowercased().contains(key) && $0.id != me }
            .map { (pid: $0.id, name: $0.name, memMB: $0.memMB) }
        let matched: [(pid: Int32, name: String, memMB: Double)]
        if !snapMatches.isEmpty {
            matched = snapMatches
        } else {
            matched = ProcScan.all()
                .filter { $0.name.lowercased().contains(key) && $0.pid != me }
                .map { (pid: $0.pid, name: $0.name, memMB: $0.memMB) }
        }
        return matched.sorted { $0.memMB > $1.memMB }.prefix(12).map { p in
                let fix = ProcActions.fix(for: ProcInfo(id: p.pid, name: p.name, cpu: 0, memMB: p.memMB))
                var acts: [CmdAction] = []
                if let t = fix.title {
                    acts.append(CmdAction(title: t, short: fix.short ?? "处理", hint: "↵", destructive: true, run: { FixRunner.perform(fix) }))
                }
                acts.append(CmdAction(title: "复制进程名", hint: "⌘C", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.name, forType: .string) }))
                acts.append(CmdAction(title: "复制 PID \(p.pid)", run: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("\(p.pid)", forType: .string) }))
                return CmdItem(id: "proc.\(p.pid)", kind: .process, title: p.name,
                               subtitle: String(format: "内存 %@ · PID %d", Fmt.mem(p.memMB), p.pid),
                               symbol: "app.dashed", tint: Color(nsColor: .secondaryLabelColor),
                               actions: acts)
            }
    }

    static func open(_ id: Page) {
        Nav.shared.sel = id
        StatusBar.shared.popover.performClose(nil)
        UIState.shared.openMain()
    }

    static func matches(_ q: String, _ hay: String) -> Bool {
        let k = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !k.isEmpty else { return false }
        return hay.lowercased().contains(k)
    }
}

// MARK: - 外壳状态
@MainActor
final class Shell: ObservableObject {
    static let shared = Shell()
    @Published var query = "" { didSet { if query != oldValue { refresh() } } }
    @Published var items: [CmdItem] = []
    @Published var sel = 0
    @Published var actionsFor: CmdItem?
    @Published var actionQuery = ""
    @Published var actionSel = 0
    weak var model: Model?
    /// 当前页面自己的列表键盘处理（↑↓ / ↵），搜索与操作面板优先
    var listHandler: ((NSEvent) -> Bool)?
    private var procWork: DispatchWorkItem?
    private var procCache: [CmdItem] = []

    var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    func refresh() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { items = []; sel = 0; procCache = []; return }
        let head = CmdIndex.pages(q) + CmdIndex.actions(q)
        items = head + procCache.filter { $0.title.lowercased().contains(q.lowercased()) || $0.subtitle.lowercased().contains(q.lowercased()) }
        sel = min(sel, max(0, items.count - 1))
        guard q.count >= 2 else { return }
        procWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            let found = CmdIndex.processes(q)
            DispatchQueue.main.async {
                guard let self, self.query.trimmingCharacters(in: .whitespaces) == q else { return }
                self.procCache = found
                self.items = CmdIndex.pages(q) + CmdIndex.actions(q) + found
            }
        }
        procWork = w
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.18, execute: w)
    }

    func move(_ d: Int) {
        guard !items.isEmpty else { return }
        sel = min(max(0, sel + d), items.count - 1)
    }

    func runCurrent() {
        guard items.indices.contains(sel), let p = items[sel].primary else { return }
        p.run()
        query = ""
        CommandPalette.shared.close()
    }

    func openActions() {
        guard items.indices.contains(sel) else {
            // 空搜索：打开当前页面的分组操作列表（当前页面 → 快捷操作 → 前往）
            actionQuery = ""; actionSel = 0
            // 2.16 N10：有选中对象时先列它的操作，后面接当前页面、快捷操作与前往
            let ctx = FooterContext.shared.actionItem(Nav.shared.sel) ?? Self.contextItem(page: Nav.shared.sel)
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? nil : .easeOut(duration: DS.motionEnter)) { actionsFor = ctx }
            return
        }
        actionQuery = ""; actionSel = 0
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduce ? nil : .easeOut(duration: DS.motionEnter)) { actionsFor = items[sel] }
    }

    static func contextItem(page: Page) -> CmdItem { ContextActions.item(page) }

    var filteredActions: [CmdAction] {
        guard let a = actionsFor else { return [] }
        let q = actionQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? a.actions : a.actions.filter { $0.title.lowercased().contains(q) }
    }

    func runAction(_ i: Int) {
        let list = filteredActions
        guard list.indices.contains(i) else { return }
        let a = list[i]
        actionsFor = nil
        a.run()
        query = ""
    }

    /// 键盘操作：返回 true 表示已消费
    func handle(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.contains(.command)
        let typing = (e.window?.firstResponder as? NSTextView) != nil
        if actionsFor != nil {
            switch e.keyCode {
            case Key.escape: actionsFor = nil; return true                     // Esc
            case Key.down: actionSel = min(actionSel + 1, max(0, filteredActions.count - 1)); return true
            case Key.up: actionSel = max(0, actionSel - 1); return true
            case Key.enter, Key.keypadEnter: runAction(actionSel); return true
            default: return typing && !cmd ? false : false
            }
        }
        if cmd, let c = e.charactersIgnoringModifiers, c == "k" { openActions(); return true }
        if cmd, let c = e.charactersIgnoringModifiers, let n = Int(c), (1...9).contains(n) {
            let list = SidebarCatalog.shortcutPages(SidebarStore.shared.layout)
            if list.indices.contains(n - 1) {
                Nav.shared.sel = list[n - 1].id
                UIState.shared.openMain()
                CommandPalette.shared.close()
                return true
            }
        }
        if e.keyCode == Key.escape {                                       // Esc
            if searching { query = ""; return true }
            if CommandPalette.shared.isOpen { CommandPalette.shared.close(); return true }
            return listHandler?(e) ?? false
        }
        if searching {
            switch e.keyCode {
            case Key.down: move(1); return true
            case Key.up: move(-1); return true
            case Key.enter, Key.keypadEnter: runCurrent(); return true
            default: break
            }
        }
        if let h = listHandler, h(e) { return true }
        return false
    }
}

// MARK: - 键盘事件接入
struct KeyRouter: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { KeyView() }
    func updateNSView(_ v: NSView, context: Context) {}
}

final class KeyView: NSView {
    private nonisolated(unsafe) var monitor: Any?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard monitor == nil, let w = window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.window === w else { return e }
            return Shell.shared.handle(e) ? nil : e
        }
    }
    deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
}

// MARK: - 侧栏
struct Sidebar: View {
    @Binding var sel: Page
    @ObservedObject var tools = SidebarStore.shared
    func item(_ p: NavPage, pinned: Bool) -> some View {
        let on = sel == p.id
        return Button { sel = p.id } label: {
            HStack(spacing: 8) {
                Image(systemName: p.icon)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 13.5, weight: on ? .semibold : .regular))   // 图标：统一等线宽单色
                    .foregroundColor(on ? accentText : DS.text.secondary)
                    .frame(width: DS.Icon.nav, height: DS.Icon.nav, alignment: .center)
                Text(p.title).font(DS.body(on ? .medium : .regular))
                    .foregroundColor(on ? .primary : DS.text.secondary)
                    .contrastTarget(on ? "sidebar.item.selected" : "sidebar.item")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                .fill(on ? AnyShapeStyle(Color.primary.opacity(0.07)) : AnyShapeStyle(Color.clear)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityIdentifier(pinned ? "sidebar.pin.\(p.id.storageKey)" : "sidebar.item.\(p.id.storageKey)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AppBrandIcon(size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Mac 一键优化").font(DS.body(.semibold))
                    Text("让 Mac 重新轻快").font(DS.cap()).foregroundColor(DS.text.secondary)
                }
            }.padding(.horizontal, 10).padding(.top, 46).padding(.bottom, 14)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    let sections = SidebarCatalog.sections(tools.layout)
                    ForEach(sections) { section in
                        SectionLabel(text: section.title == "收藏" ? L.text("收藏", "Favorites") : section.title)
                            .accessibilityIdentifier(section.title == "收藏" ? "sidebar.favorites" : "sidebar.group.\(section.title)")
                        ForEach(section.pages) { item($0, pinned: section.title == "收藏") }
                    }
                }.padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 12, weight: .regular))   // 图标：底部安全提示
                Text("清理先进废纸篓").font(DS.cap())
            }.foregroundColor(DS.text.secondary).padding(.horizontal, 16).padding(.bottom, 12)
        }
        .frame(width: 208).frame(maxHeight: .infinity, alignment: .top)
        .background(Vibrancy(material: .sidebar, solid: DS.sidebar))
        .overlay(alignment: .trailing) { Rectangle().fill(DS.separator).frame(width: 1) }
    }
}

// MARK: - 顶部搜索栏
struct TopBar: View {
    @ObservedObject var shell = Shell.shared
    var body: some View {
        HStack(spacing: 8) {
            SearchField(text: $shell.query, autoFocus: false)
                .frame(maxWidth: 460)
            Spacer(minLength: 8)
            Button { shell.openActions() } label: {
                HStack(spacing: 5) { Text("操作").font(DS.sub()); Kbd(text: "⌘K") }
            }
            .buttonStyle(.plain).help("查看当前选中项的操作")
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background(Vibrancy(material: .headerView, solid: DS.window))
        .overlay(alignment: .bottom) { Hairline() }
    }
}

// MARK: - 底部操作栏
// BottomBar 见 FooterContext.swift（2.16 N10：底栏跟随当前对象）

// MARK: - 搜索结果
struct SearchResults: View {
    @ObservedObject var shell = Shell.shared
    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(Array(shell.items.enumerated()), id: \.element.id) { i, item in
                    if i == 0 || shell.items[i - 1].kind != item.kind {
                        SectionLabel(text: item.kind.rawValue)
                    }
                    ListRow(icon: item.icon, symbol: item.symbol, tint: item.tint, title: item.title,
                            subtitle: item.subtitle, selected: shell.sel == i,
                            action: { shell.sel = i; shell.runCurrent() }) {
                        if let p = item.primary {
                            HStack(spacing: 6) {
                                if let s = p.short {
                                    Text(s).font(DS.sub()).lineLimit(1)
                                        .foregroundColor(shell.sel == i ? DS.text.onSelectionSecondary : DS.text.secondary)
                                }
                                Kbd(text: "↵", on: shell.sel == i)
                            }
                        }
                    }.id(item.id)
                }
                if shell.items.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "没有找到「\(shell.query)」",
                               sub: "可以试试页面名、操作名，或进程名")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
    }
}

// MARK: - ⌘K 操作面板
struct ActionPanel: View {
    @ObservedObject var shell = Shell.shared
    var body: some View {
        ZStack {
            Color.black.opacity(0.16).ignoresSafeArea().onTapGesture { shell.actionsFor = nil }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    IconBadge(symbol: shell.actionsFor?.symbol ?? "bolt", tint: shell.actionsFor?.tint ?? accent, size: DS.Icon.compact)
                    Text(shell.actionsFor?.title ?? "").font(DS.body(.medium)).lineLimit(1)
                    Spacer()
                    Kbd(text: "esc")
                }.padding(.horizontal, 10).padding(.top, 8)
                SearchField(text: $shell.actionQuery, placeholder: "搜索操作", autoFocus: true)
                    .padding(.horizontal, 8).padding(.bottom, 8)
                Hairline()
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 1) {
                        let list = shell.filteredActions
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                            if let g = a.group, i == 0 || list[i - 1].group != g {
                                Text(g).font(DS.cap(.semibold)).foregroundColor(DS.text.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.top, i == 0 ? 2 : 8).padding(.bottom, 2)
                                    .accessibilityIdentifier("cmdk.group.\(g)")
                            }
                            HStack(spacing: 8) {
                                Text(a.title).font(DS.body(a.destructive ? .medium : .regular))
                                    .foregroundColor(a.destructive && shell.actionSel != i ? DS.text.bad : (shell.actionSel == i ? DS.text.onSelection : .primary)).lineLimit(1)
                                Spacer()
                                if let h = a.hint { Kbd(text: h) }
                            }
                            .padding(.horizontal, 8).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                                .fill(shell.actionSel == i ? AnyShapeStyle(DS.selectionFill) : AnyShapeStyle(Color.clear)))
                            .foregroundColor(shell.actionSel == i ? .white : .primary)
                            .contentShape(Rectangle())
                            .onTapGesture { shell.runAction(i) }
                        }
                    }.padding(6)
                }.frame(maxHeight: 380)
            }
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).strokeBorder(DS.borderStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        }
    }
}

// MARK: - 全局命令面板
struct CommandPaletteView: View {
    @ObservedObject var shell = Shell.shared
    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $shell.query, placeholder: "搜索页面、操作或进程，回车执行", autoFocus: true,
                        onSubmit: { shell.runCurrent() })
                .padding(10)
            Hairline()
            SearchResults(shell: shell)
            Hairline()
            HStack(spacing: 10) {
                Text("全局命令").font(DS.cap()).foregroundColor(DS.text.secondary)
                Spacer()
                Kbd(text: "↵"); Text("执行").font(DS.cap()).foregroundColor(DS.text.secondary)
                Kbd(text: "⌘K"); Text("更多操作").font(DS.cap()).foregroundColor(DS.text.secondary)
                Kbd(text: "esc"); Text("关闭").font(DS.cap()).foregroundColor(DS.text.secondary)
            }.padding(.horizontal, 12).frame(height: 30)
        }
        .frame(width: 620, height: 440)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(DS.borderStrong, lineWidth: 1))
        .overlay(alignment: .center) {
            if shell.actionsFor != nil { ActionPanel(shell: shell) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(KeyRouter())   // 全局面板自己的 ↑↓ / ↵ / Esc / ⌘K
    }
}

final class PaletteWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class CommandPalette: NSObject {
    static let shared = CommandPalette()
    private var window: NSWindow?
    var isOpen: Bool { window?.isVisible == true }

    func toggle() { isOpen ? close() : open() }

    func open() {
        let w = window ?? make()
        window = w
        Shell.shared.query = ""
        w.setContentSize(NSSize(width: 620, height: 440))
        if let s = NSScreen.main {
            let f = s.visibleFrame
            w.setFrameOrigin(NSPoint(x: f.midX - 310, y: f.midY - 120))
        }
        SplitController.shared.capture()   // 激活本 App 之前记下目标应用
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(w.contentView)
    }

    func close() { window?.orderOut(nil); Shell.shared.query = "" }

    private func make() -> NSWindow {
        let w = PaletteWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 440),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true
        w.level = .floating; w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        w.contentView = NSHostingView(rootView: CommandPaletteView())
        return w
    }

    // MARK: 全局热键（Carbon，不需要辅助功能权限；2.17 起注册统一走 HotKeyCenter，按键 id 分发）
    static let defCode: UInt32 = 49            // Space
    static let defMods: UInt32 = UInt32(optionKey)
    var shortcut: (code: UInt32, mods: UInt32) {
        HotKeySlot.palette.stored() ?? (code: Self.defCode, mods: Self.defMods)
    }
    func saveShortcut(code: UInt32, mods: UInt32) {
        HotKeySlot.palette.save(code: code, mods: mods)
        installHotKey()
    }
    func installHotKey() {
        let s = shortcut
        hotKeyStatus = HotKeyCenter.shared.register(HotKeySlot.palette.hkID, code: s.code, mods: s.mods) { [weak self] in self?.toggle() }
    }
    /// 2.14：注册结果（被其他应用占用时不是 noErr），设置页据此提示
    private(set) var hotKeyStatus: OSStatus = noErr
    var hotKeyFailed: Bool { hotKeyStatus != noErr }
    static func label(code: UInt32, mods: UInt32) -> String {
        var s = ""
        if mods & UInt32(controlKey) != 0 { s += "⌃" }
        if mods & UInt32(optionKey) != 0 { s += "⌥" }
        if mods & UInt32(shiftKey) != 0 { s += "⇧" }
        if mods & UInt32(cmdKey) != 0 { s += "⌘" }
        // 2.17：ANSI 键位码 → 字符（补全字母/数字/F 键，避免录了字母键显示成别的字符）
        let map: [UInt32: String] = [
            49: "Space", 36: "Return", 48: "Tab", 53: "Esc", 51: "Delete",
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J",
            40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T",
            32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
            18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let n = map[code] { s += n } else { s += "键\(code)" }
        return s
    }
}

// MARK: - 设置页（全局快捷键录制）
struct SettingsPage: View {
    @ObservedObject var ui = UIState.shared
    @ObservedObject var alerts = BatteryAlerts.shared
    @ObservedObject var ka = KeepAwake.shared
    @ObservedObject var dock = DockMode.shared
    @ObservedObject var panelPrefs = PanelPrefs.shared
    @State private var recordingSlot: HotKeySlot?
    @State private var monitor: Any?
    @State private var hkTick = 0   // 录制后刷新各槽位的键位文字与失败状态
    @State private var loginError: String?
    @ObservedObject var sidebar = SidebarStore.shared
    @ObservedObject var rules = DiagnosticRulesStore.shared
    @State private var newIgnoreApp = ""
    @State private var showNotices = false
    @State private var reportCopied = false

    var body: some View {
        // 2.17：快捷键行增加后页面加高，按规范改为「摘要不滚动、详情局部滚动」
        PageScaffold(padding: 20) {
            PageHeader(title: L.text("设置", "Settings"))
        } details: {
            VStack(alignment: .leading, spacing: 14) {
                SettingsLicenseSection()
                InsetGroup(title: "全局快捷键", sub: "系统级热键，无需辅助功能权限，任意界面随时唤起。") {
                    let _ = hkTick
                    ForEach(Array(HotKeySlot.allCases.enumerated()), id: \.element) { idx, slot in
                        if idx > 0 { Hairline().padding(.leading, 38) }
                        hotkeyRow(slot)
                    }
                }
                InsetGroup(title: "菜单栏与面板") {
                    SettingRow(symbol: "menubar.rectangle", tint: accent, title: "在菜单栏显示实时指标", sub: "关闭后停止低频采样") {
                        Toggle("", isOn: $ui.menuBar).toggleStyle(.switch).controlSize(.small).labelsHidden()
                            .accessibilityIdentifier("set.menubar")
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "gauge", tint: DS.metric.cpu, title: "菜单栏显示内容", sub: "") {
                        Picker("", selection: $alerts.settings.menuIndicator) {
                            Text("CPU 占用").tag("cpu"); Text("健康分").tag("score")
                            Text("电池图标").tag("battery"); Text("网速").tag("net")
                            Text("合并状态").tag("trio")
                        }.labelsHidden().frame(width: 120).accessibilityIdentifier("set.indicator")
                    }
                    if alerts.settings.menuIndicator == "trio" {
                        TrioSettings().padding(.leading, 38).padding(.trailing, 12).padding(.vertical, 8)
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "square.grid.2x2", tint: DS.metric.network, title: "面板快捷操作", sub: "已选 \(panelPrefs.ids.count) 项：" + panelPrefs.selectedActions().map(\.title).joined(separator: "、")) {
                        QuickActionEditMenu { Text("选择…").font(DS.sub(.medium)).foregroundColor(accentText) }
                            .accessibilityIdentifier("set.quickActions")
                    }
                }
                InsetGroup(title: "启动与常驻模式") {
                    SettingRow(symbol: "power", tint: good, title: "登录时自动启动", sub: "默认关闭") {
                        Toggle("", isOn: Binding(get: { ui.login }, set: { loginError = Actions.setLogin($0); ui.login = Actions.loginEnabled }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden()
                            .accessibilityIdentifier("set.login")
                    }
                    if let e = loginError {
                        StateLine(kind: .failed, text: "登录项没有设置成功：" + e, detail: "可以到系统设置的「登录项与扩展」里手动打开或关闭。",
                                  actions: [StateAction(title: "登录项设置", symbol: "gearshape") { SMAppService.openSystemSettingsLoginItems() }], id: "set.login.state")
                            .padding(.leading, 38).padding(.trailing, 8).padding(.vertical, 4)
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "sun.max", tint: warn, title: "常亮",
                               sub: ka.pausedOnBattery ? "当前使用电池已自动暂停，重新插电后自动恢复" : "临时阻止自动息屏，关闭后恢复系统默认") {
                        Toggle("", isOn: Binding(get: { ka.on || ka.pausedOnBattery }, set: { if $0 != (ka.on || ka.pausedOnBattery) { ka.toggle() } }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden().accessibilityIdentifier("set.awake")
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "battery.50", tint: DS.metric.battery, title: "拔掉电源时自动暂停常亮",
                               sub: "用电池时自动释放防息屏锁，防止忘关耗电；插回电源自动恢复") {
                        Toggle("", isOn: $ka.pauseOnBattery)
                            .toggleStyle(.switch).controlSize(.small).labelsHidden().accessibilityIdentifier("set.awake.pauseOnBattery")
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "powerplug", tint: DS.metric.battery, title: "接显示器模式", sub: "插电并连接外接屏时，息屏仍保持网络") {
                        Toggle("", isOn: Binding(get: { dock.enabled }, set: { dock.setEnabled($0) }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden().accessibilityIdentifier("set.dock")
                    }
                }
                diagnosticRulesEditor
                sidebarEditor
                InsetGroup(title: L.text("关于与合规", "About & Notices"), sub: L.text("专为 AI IDE 与 4K 外接屏打造——不重启也能告别卡顿", "Fix Mac lag under AI IDEs & 4K monitors — without restarting.")) {
                    SettingRow(symbol: "info.circle", tint: accent, title: "Mac 一键优化 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")", sub: "纯本地运行，不上传任何数据") {
                        Button("介绍页") { NSWorkspace.shared.open(URL(string: "https://yostyang.github.io/mac-optimizer/")!) }
                            .buttonStyle(PillButton(filled: false))
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "arrow.down.circle", tint: good, title: "检查更新", sub: "到 GitHub Releases 下载最新版") {
                        Button("打开发布页") { NSWorkspace.shared.open(URL(string: "https://github.com/yostyang/mac-optimizer/releases/latest")!) }
                            .buttonStyle(PillButton(filled: false))
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "lock.shield", tint: good,
                               title: L.text("隐私与零遥测承诺", "Privacy & Zero Telemetry"),
                               sub: L.text("纯原生 Swift / AppKit 本地运行，无第三方分析 SDK，仅在手动激活授权时校验", "100% native Swift/AppKit. No analytics SDKs. Network is only used for license activation.")) {
                        Button(L.text("第三方致谢", "Notices")) { showNotices = true }
                            .buttonStyle(PillButton(filled: false))
                            .accessibilityIdentifier("set.about.notices")
                    }
                    Hairline().padding(.leading, 38)
                    SettingRow(symbol: "photo.on.rectangle.angled", tint: DS.metric.memory,
                               title: L.text("优化战报图与欢迎卡", "Report Card & Welcome"),
                               sub: L.text("一键复制可分享的深色战报图，或重新打开 30 秒体检欢迎卡", "Copy a shareable dark report card or reopen the 30s welcome scan")) {
                        HStack(spacing: 6) {
                            Button(reportCopied ? L.text("已复制", "Copied") : L.text("复制战报图", "Copy Card")) {
                                reportCopied = ReportCardRenderer.copyToPasteboard(OptimizationReport.fromStats())
                            }
                            .buttonStyle(PillButton(filled: false))
                            .accessibilityIdentifier("set.about.shareReport")
                            Button(L.text("欢迎卡", "Welcome")) {
                                OnboardingStore.shared.reopen()
                            }
                            .buttonStyle(PillButton(filled: false))
                            .accessibilityIdentifier("set.about.welcome")
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button("打开菜单栏面板") { if let b = StatusBar.shared.item?.button { StatusBar.shared.show(from: b) } }
                        .buttonStyle(PillButton(filled: false))
                    Button("退出 Mac 一键优化") { NSApp.terminate(nil) }.buttonStyle(PillButton(filled: false))
                    Spacer()
                    Text("品牌紫取自 App 图标；渐变只留在健康分圆环").font(DS.cap()).foregroundColor(DS.text.secondary)
                }.padding(.top, 2)
            }
        }
        .sheet(isPresented: $showNotices) {
            ThirdPartyNoticesSheet()
        }
        .onDisappear { stop() }
    }

    var diagnosticRulesEditor: some View {
        InsetGroup(title: "诊断规则（高内存与忽略名单）", sub: "自定义一键体检的高内存提示阈值，或把不想被提示退出的应用加入忽略名单。") {
            SettingRow(symbol: "memorychip", tint: warn,
                       title: String(format: "高内存提示阈值：%.1f GB", rules.config.highMemoryThresholdGB),
                       sub: "超过该值的非浏览器应用将在概览体检中提醒") {
                HStack(spacing: 6) {
                    Button("−") { rules.setThreshold(max(1.0, rules.config.highMemoryThresholdGB - 0.5)) }
                        .buttonStyle(PillButton(filled: false)).accessibilityIdentifier("set.rules.minus")
                    Text(String(format: "%.1f GB", rules.config.highMemoryThresholdGB))
                        .font(DS.num(13, .semibold)).frame(width: 54, alignment: .center)
                    Button("+") { rules.setThreshold(min(16.0, rules.config.highMemoryThresholdGB + 0.5)) }
                        .buttonStyle(PillButton(filled: false)).accessibilityIdentifier("set.rules.plus")
                }
            }
            Hairline().padding(.leading, 38)
            SettingRow(symbol: "eye.slash", tint: accent, title: "忽略应用名单",
                       sub: rules.config.ignoredApps.isEmpty ? "当前未忽略任何应用" : "已忽略 \(rules.config.ignoredApps.count) 个应用，体检与资源排行不提示退出") {
                HStack(spacing: 6) {
                    TextField("输入应用名（如 Xcode）", text: $newIgnoreApp)
                        .textFieldStyle(.roundedBorder).frame(width: 160)
                        .accessibilityIdentifier("set.rules.ignoreInput")
                    Button("添加") {
                        if rules.addIgnored(newIgnoreApp) { newIgnoreApp = "" }
                    }.buttonStyle(PillButton(filled: false)).accessibilityIdentifier("set.rules.add")
                }
            }
            if !rules.config.ignoredApps.isEmpty {
                HStack(spacing: 6) {
                    ForEach(rules.config.ignoredApps, id: \.self) { name in
                        HStack(spacing: 4) {
                            Text(name).font(DS.sub(.medium))
                            Button("×") { rules.removeIgnored(name) }
                                .buttonStyle(.plain).font(DS.sub(.semibold)).foregroundColor(DS.text.secondary)
                                .accessibilityIdentifier("set.rules.remove.\(name)")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: DS.r.pill, style: .continuous).fill(accent.opacity(0.12)))
                    }
                    Spacer(minLength: 0)
                    Button("恢复默认") { rules.reset() }
                        .buttonStyle(.plain).font(DS.sub()).foregroundColor(DS.text.secondary)
                        .accessibilityIdentifier("set.rules.reset")
                }
                .padding(.leading, 40).padding(.trailing, 8).padding(.bottom, 6)
            }
        }
    }

    var sidebarEditor: some View {
        InsetGroup(
            title: L.text("侧栏工具", "Sidebar tools"),
            sub: L.text("收藏的工具会出现在侧栏顶部。上下箭头只在同一组里调整顺序。设置始终留在最后。", "Favorite tools appear at the top of the sidebar. The arrows reorder a tool inside its own group. Settings stays last.")
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if !sidebar.layout.favorites.isEmpty {
                    Text(L.text("收藏", "Favorites")).font(DS.cap(.semibold)).foregroundColor(DS.text.secondary)
                    ForEach(sidebar.layout.favorites, id: \.self) { key in
                        if let page = SidebarCatalog.page(key) {
                            HStack(spacing: 8) {
                                Text(page.title).font(DS.body()).lineLimit(1)
                                Spacer(minLength: 8)
                                Button(L.text("上移", "Up")) { sidebar.moveFavorite(key, by: -1) }
                                    .font(DS.sub()).buttonStyle(.plain)
                                    .accessibilityIdentifier("sidebar.pinup.\(key)")
                                Button(L.text("下移", "Down")) { sidebar.moveFavorite(key, by: 1) }
                                    .font(DS.sub()).buttonStyle(.plain)
                                    .accessibilityIdentifier("sidebar.pindown.\(key)")
                            }
                        }
                    }
                    Hairline().padding(.vertical, 2)
                }
                ForEach(navGroups.filter { $0 != "设置" }, id: \.self) { group in
                    Text(group).font(DS.cap(.semibold)).foregroundColor(DS.text.secondary)
                    ForEach(SidebarCatalog.pages(in: group, layout: sidebar.layout)) { page in
                        let key = page.id.storageKey
                        let pinned = sidebar.layout.favorites.contains(key)
                        HStack(spacing: 8) {
                            Text(page.title).font(DS.body()).lineLimit(1)
                            Spacer(minLength: 8)
                            Button(pinned ? L.text("已收藏", "Favorited") : L.text("收藏", "Favorite")) { sidebar.toggleFavorite(key) }
                                .font(DS.sub()).buttonStyle(.plain)
                                .accessibilityIdentifier("sidebar.fav.\(key)")
                            Button(L.text("上移", "Up")) { sidebar.move(key, by: -1) }
                                .font(DS.sub()).buttonStyle(.plain)
                                .accessibilityIdentifier("sidebar.up.\(key)")
                            Button(L.text("下移", "Down")) { sidebar.move(key, by: 1) }
                                .font(DS.sub()).buttonStyle(.plain)
                                .accessibilityIdentifier("sidebar.down.\(key)")
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.editor")
    }

    /// 2.17：每个快捷键槽位一行（键位徽章 + 录制/清除），注册失败时下面带状态条
    func hotkeyRow(_ slot: HotKeySlot) -> some View {
        let rec = recordingSlot == slot
        return VStack(spacing: 1) {
            SettingRow(symbol: slot.symbol, tint: accent, title: slot.title, sub: rec ? "按下新的快捷键…（需要 ⌘⌥⌃⇧ 中的至少一个）" : slot.sub) {
                HStack(spacing: 8) {
                    Kbd(text: rec ? "…" : slot.label())
                    Button(rec ? "取消" : "录制") { rec ? stop() : start(slot) }
                        .buttonStyle(PillButton(filled: false))
                        .accessibilityIdentifier("set.hotkey.\(slot.slug)")
                    if slot != .palette, slot.stored() != nil {
                        Button("清除") { slot.clear(); slot.install(); hkTick += 1 }
                            .buttonStyle(PillButton(filled: false))
                            .accessibilityIdentifier("set.hotkey.clear.\(slot.slug)")
                    }
                }
            }
            if HotKeyCenter.shared.failed(slot.hkID) {
                StateLine(kind: .failed, text: "\(slot.label()) 没有注册成功，可能已被输入法或其他应用占用", detail: "换一个组合再录制；在此之前可以从菜单栏或主窗口操作。",
                          actions: [StateAction(title: "重新录制", symbol: "keyboard") { start(slot) }], id: "set.hotkey.state.\(slot.slug)")
                    .padding(.leading, 38).padding(.trailing, 8).padding(.vertical, 4)
            }
        }
    }

    func start(_ slot: HotKeySlot) {
        stop()
        recordingSlot = slot
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !f.isEmpty else { return nil }
            var m: UInt32 = 0
            if f.contains(.command) { m |= UInt32(cmdKey) }
            if f.contains(.option) { m |= UInt32(optionKey) }
            if f.contains(.control) { m |= UInt32(controlKey) }
            if f.contains(.shift) { m |= UInt32(shiftKey) }
            slot.save(code: UInt32(e.keyCode), mods: m)
            slot.install()
            hkTick += 1
            stop()
            return nil
        }
    }

    func stop() {
        recordingSlot = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}

struct ThirdPartyNoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var noticesText: String {
        if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
            return text
        }
        return "Mac Optimizer is built with Apple native frameworks (SwiftUI, AppKit, IOKit, CryptoKit, Security, ServiceManagement) with zero third-party analytics or tracking SDKs."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L.text("开源与第三方致谢", "Third-Party Notices")).font(DS.title(.semibold))
                Spacer()
                Button(L.text("关闭", "Close")) { dismiss() }
                    .buttonStyle(PillButton(filled: false))
                    .accessibilityIdentifier("notices.close")
            }
            ScrollView {
                Text(noticesText)
                    .font(DS.sub())
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(DS.card))
            .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
        }
        .padding(18)
        .frame(width: 560, height: 400)
    }
}
