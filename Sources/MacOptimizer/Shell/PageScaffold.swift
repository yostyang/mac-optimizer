// 2.13 页面骨架（摘要不滚动、详情局部滚动）、LayoutGate、底栏与 ⌘K 上下文动作（从 Split/V213.swift 拆出）。
import AppKit
import SwiftUI

// MARK: - 摘要区与页面骨架（测试门槛 A：摘要不滚动，详情可局部滚动）
/// 摘要区标记：一个真实的 NSView，铺在摘要区背后。`MOTests.fits` 据此判断摘要在一屏之内、不在滚动区域里，
/// 并且只允许摘要下方的滚动区域超出（详情局部滚动）。不接收点击。
final class SummaryMarkerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityIsIgnored() -> Bool { true }
}
struct SummaryMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> SummaryMarkerView { SummaryMarkerView() }
    func updateNSView(_ v: SummaryMarkerView, context: Context) {}
}
extension View {
    /// 标记为页面摘要（标题、结论、主操作）：放在滚动区域外面
    func pageSummary() -> some View { background(SummaryMarker().allowsHitTesting(false)) }
}

/// 详情区里某块内容刚展开时，请求把它滚到滚动区顶部。macOS 的辅助功能树经常只包含滚动区里看得见的控件。
struct PageAnchor: Equatable { var id: String; var token: Int }
private struct PageAnchorKey: PreferenceKey {
    static let defaultValue: PageAnchor? = nil
    static func reduce(value: inout PageAnchor?, nextValue: () -> PageAnchor?) {
        if let next = nextValue() { value = next }
    }
}
extension View {
    func pageScrollTo(_ id: String, token: Int) -> some View {
        preference(key: PageAnchorKey.self, value: PageAnchor(id: id, token: token))
    }
}

/// 页面骨架：摘要固定在顶部，详情在下方单独滚动（不显示滚动条）；2.14 可加固定底栏（例如清理页的汇总）
struct PageScaffold<S: View, D: View, F: View>: View {
    var spacing: CGFloat = DS.cardGap
    var padding: CGFloat = 16
    let summary: S
    let details: D
    let footer: F
    @State private var lastScroll: PageAnchor?
    init(spacing: CGFloat = DS.cardGap, padding: CGFloat = 16, @ViewBuilder summary: () -> S, @ViewBuilder details: () -> D, @ViewBuilder footer: () -> F) {
        self.spacing = spacing; self.padding = padding; self.summary = summary(); self.details = details(); self.footer = footer()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            summary.pageSummary()
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    details.frame(maxWidth: .infinity, alignment: .topLeading).padding(.bottom, 4)
                }
                .onPreferenceChange(PageAnchorKey.self) { anchor in
                    guard let anchor, anchor != lastScroll else { return }
                    lastScroll = anchor
                    // 展开的内容这一帧可能还没有高度，下一拍再滚一次，保证新按钮进入可视区域。
                    DispatchQueue.main.async { proxy.scrollTo(anchor.id, anchor: .top) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { proxy.scrollTo(anchor.id, anchor: .top) }
                }
            }
            footer
        }
        .padding(padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
extension PageScaffold where F == EmptyView {
    init(spacing: CGFloat = DS.cardGap, padding: CGFloat = 16, @ViewBuilder summary: () -> S, @ViewBuilder details: () -> D) {
        self.init(spacing: spacing, padding: padding, summary: summary, details: details, footer: { EmptyView() })
    }
}

/// 门槛 A 的判定（纯函数，便于自检）：返回问题描述，空数组表示通过。
/// - 没有摘要标记：沿用旧规则，所有滚动区域都必须放得下。
/// - 有摘要标记：摘要不能在滚动区域里、必须完整在可见范围内；超出的滚动区域必须整个位于摘要下方。
/// - 任何情况下都不允许出现常驻（legacy）滚动条。
@MainActor
enum LayoutGate {
    struct Verdict { var problems: [String]; var summaries: Int; var scrolls: Int; var scrolledDetails: Int }
    static func evaluate(_ root: NSView) -> Verdict {
        var scrolls: [NSScrollView] = [], markers: [NSView] = []
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView { scrolls.append(s) }
            if v is SummaryMarkerView { markers.append(v) }
            v.subviews.forEach(walk)
        }
        walk(root)
        func inScroll(_ v: NSView) -> Bool {
            var p = v.superview
            while let x = p, x !== root { if x is NSScrollView { return true }; p = x.superview }
            return false
        }
        /// 统一换成「y 向下」的坐标：top 越小越靠上
        func topDown(_ v: NSView) -> CGRect {
            let r = v.convert(v.bounds, to: root)
            if root.isFlipped { return r }
            return CGRect(x: r.minX, y: root.bounds.height - r.maxY, width: r.width, height: r.height)
        }
        var problems: [String] = [], details = 0
        let screen = root.bounds.insetBy(dx: -1, dy: -1)
        var summaryBottom: CGFloat? = nil
        for m in markers {
            let r = topDown(m)
            if inScroll(m) { problems.append("摘要在滚动区域里") }
            if !screen.contains(r) { problems.append("摘要超出可见范围 \(Int(max(r.maxY - root.bounds.height, -r.minY))) pt") }
            summaryBottom = max(summaryBottom ?? 0, r.maxY)
        }
        for s in scrolls {
            if s.hasVerticalScroller, let sc = s.verticalScroller, !sc.isHidden, sc.alphaValue > 0, s.scrollerStyle == .legacy { problems.append("有滚动条") }
            guard let doc = s.documentView else { continue }
            let over = doc.frame.height - s.contentView.bounds.height
            guard over > 1 else { continue }
            if let bottom = summaryBottom, !inScroll(s), topDown(s).minY >= bottom - 1 { details += 1; continue }
            problems.append("内容超出 \(Int(over)) pt")
        }
        return Verdict(problems: problems, summaries: markers.count, scrolls: scrolls.count, scrolledDetails: details)
    }
}


// MARK: - 上下文动作（底栏按钮 + 分组的 ⌘K 列表）
@MainActor
enum ContextActions {
    static let pageGroup = "当前页面", quickGroup = "快捷操作", goGroup = "前往"

    /// 当前页面的动作；底栏常驻显示前 2 个
    static func page(_ p: Page) -> [CmdAction] {
        switch p {
        case .overview:
            return [CmdAction(title: "一键体检", short: "体检", group: pageGroup, run: { Shell.shared.model?.scan() })]
        case .monitor:
            return [CmdAction(title: "刷新读数", short: "刷新", group: pageGroup, run: { Monitor.shared.sampleNow() })]
        case .battery:
            let cc = ChargeClient.shared
            guard cc.phase == .ready else { return [] }
            let on = cc.st.settings.enabled
            return [CmdAction(title: on ? "关闭充电上限" : "开启充电上限 \(cc.st.settings.limit)%", short: on ? "关闭上限" : "开启上限",
                              group: pageGroup, run: { cc.setLimit(cc.st.settings.limit, enabled: !on) })]
        case .network:
            return [CmdAction(title: "重新诊断网络", short: "重新诊断", group: pageGroup, run: { NetDiag.shared.run() })]
        case .clean:
            return [CmdAction(title: "重新扫描", short: "扫描", group: pageGroup, run: { CleanStore.shared.scan() })]
        case .split:
            var acts = SplitController.commands("分区").flatMap { $0.actions }.map { a in
                CmdAction(title: a.title, short: a.short, hint: a.hint, destructive: a.destructive, group: "分区", run: a.run)
            }
            acts += WorkController.shared.commandItems("工作模式").map { item in
                CmdAction(title: item.title, hint: "↵", group: "工作模式", run: { item.primary?.run() })
            }
            return acts
        default:
            return []
        }
    }
    /// 空搜索时 ⌘K 打开的分组列表：当前页面 → 快捷操作 → 前往
    static func item(_ p: Page) -> CmdItem {
        var acts = page(p)
        for a in QuickActionList.all() {
            let st = a.stateLabel()
            acts.append(CmdAction(title: a.title + (st.isEmpty ? "" : "（\(st)）"), short: a.title, group: quickGroup, run: a.run))
        }
        if p != .overview {
            acts.append(CmdAction(title: "一键体检", group: quickGroup, run: {
                Nav.shared.sel = .overview; UIState.shared.openMain()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Shell.shared.model?.scan() }
            }))
        }
        for g in navGroups where g != "设置" {
            guard let first = navPages.first(where: { $0.group == g && $0.id != p }) else { continue }
            acts.append(CmdAction(title: "打开「\(first.title)」", short: g, group: goGroup, run: { CmdIndex.open(first.id) }))
        }
        if p != .settings { acts.append(CmdAction(title: "打开「设置」", group: goGroup, run: { CmdIndex.open(.settings) })) }
        let np = navPages.first { $0.id == p }
        return CmdItem(id: p == .split ? "ctx.split" : "ctx.\(p.storageKey)", kind: .action, title: np?.title ?? "操作",
                       subtitle: "当前页面的操作", symbol: np?.icon ?? "bolt", actions: acts)
    }
}


// MARK: - 底栏上下文动作按钮
struct BarButton: View {
    let title: String
    var kbd: String? = nil
    var id: String
    let run: () -> Void
    var body: some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Text(title).font(DS.sub(.medium)).foregroundColor(.primary).lineLimit(1).contrastTarget("bottom.action")
                if let kbd { Kbd(text: kbd) }
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id).accessibilityLabel(title)
    }
}
