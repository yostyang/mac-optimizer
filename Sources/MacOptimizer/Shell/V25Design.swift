// v2.5 设计基础：中性灰阶 + 品牌紫（取自 App 图标那道紫→蓝弧线的紫）
// 只借鉴 Raycast 的交互模式（列表、⌘K、快捷键提示），不使用它的标志、图标与配色。
import SwiftUI
import AppKit

// MARK: - 令牌
/// DS.text 里同名的 good/warn/bad 会遮住全局状态色，这里留一份别名供 tone() 比较
private let statusGood = good, statusWarn = warn, statusBad = bad

enum DS {
    // Tone UI 90/9/1 暖中性表面体系：浅色暖纸（Sand）；深色暖黑曜石（Warm Obsidian），严格保持 sidebar < window < card < raised 正向明度阶梯
    static let window = dyn(NSColor(srgbRed: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xF5 / 255.0, alpha: 1),
                            NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x15 / 255.0, alpha: 1))   // #F7F7F5 / #161615
    static let card = dyn(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                          NSColor(srgbRed: 0x1E / 255.0, green: 0x1E / 255.0, blue: 0x1C / 255.0, alpha: 1))      // #FFFFFF / #1E1E1C
    static let raised = dyn(NSColor(srgbRed: 0xFA / 255.0, green: 0xF9 / 255.0, blue: 0xF7 / 255.0, alpha: 1),
                            NSColor(srgbRed: 0x26 / 255.0, green: 0x26 / 255.0, blue: 0x24 / 255.0, alpha: 1))    // #FAF9F7 / #262624
    static let sidebar = dyn(NSColor(srgbRed: 0xF1 / 255.0, green: 0xF1 / 255.0, blue: 0xEE / 255.0, alpha: 1),
                             NSColor(srgbRed: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x10 / 255.0, alpha: 1))   // #F1F1EE / #111110
    // 描边：克制 1px 细线，深色暖黑卡片搭配顶部 1px 微高光（rim）
    static let border = dyn(NSColor.black.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0.09))
    static let borderStrong = dyn(NSColor.black.withAlphaComponent(0.13), NSColor.white.withAlphaComponent(0.16))
    static let rim = dyn(NSColor.clear, NSColor.white.withAlphaComponent(0.08))
    static let separator = dyn(NSColor.black.withAlphaComponent(0.055), NSColor.white.withAlphaComponent(0.075))
    static let hover = dyn(NSColor.black.withAlphaComponent(0.035), NSColor.white.withAlphaComponent(0.045))
    static let press = dyn(NSColor.black.withAlphaComponent(0.065), NSColor.white.withAlphaComponent(0.075))

    // 圆角只保留 3 种
    enum r { static let card: CGFloat = 12; static let control: CGFloat = 6; static let pill: CGFloat = 999 }
    // 2.31/2.32 图标尺寸语义令牌（取代散落的硬编码尺寸）
    enum Icon {
        static let inline: CGFloat = 14
        static let nav: CGFloat = 16
        static let compact: CGFloat = 18
        static let panel: CGFloat = 20
        static let badge: CGFloat = 24
        static let hero: CGFloat = 32
    }
    static let cardPadding: CGFloat = 16
    static let cardGap: CGFloat = 12
    /// 菜单栏面板里的指标卡、电池宽卡和主窗口紧凑 Tile 的内边距（更紧凑的一档）
    static let tilePadding: CGFloat = 10
    /// 带标题的 `Card`（电池、显示器、网络等详情页）。2.12 仍为 12：改成 16 时电池页在最小窗口（1080×720）超出 28 pt，
    /// 违反「不滚动」测试；2.13 把规则改成「摘要不滚、详情局部滚动」后再统一到 cardPadding
    static let titledCardPadding: CGFloat = 16

    // 2.12 文字承载色：只给文字用，和品牌色、状态图形色、指标色分开。
    // 图标、圆环、曲线、进度条继续用 accent / good / warn / bad；小字一律用这里的令牌。
    // 取值按 WCAG sRGB 相对亮度计算，浅深两套在 window / card / raised / sidebar 上都 ≥ 4.5:1（见 V212Tests）。
    enum text {
        /// 次级文字：说明、单位、列头、角标。浅色保持 #62626E，深色采用暖中性 #B5B3AD（全表面 ≥ 5.2:1）
        static let secondary = dyn(NSColor(srgbRed: 0x62 / 255.0, green: 0x62 / 255.0, blue: 0x6E / 255.0, alpha: 1),
                                   NSColor(srgbRed: 0xB5 / 255.0, green: 0xB3 / 255.0, blue: 0xAD / 255.0, alpha: 1))   // #62626E / #B5B3AD
        /// 正常 / 完成的文字
        static let good = dyn(NSColor(srgbRed: 0x08 / 255.0, green: 0x74 / 255.0, blue: 0x4F / 255.0, alpha: 1),
                              NSColor(srgbRed: 0x4A / 255.0, green: 0xDE / 255.0, blue: 0x9B / 255.0, alpha: 1))       // #08744F / #4ADE9B
        /// 注意的文字
        static let warn = dyn(NSColor(srgbRed: 0x8B / 255.0, green: 0x51 / 255.0, blue: 0x00 / 255.0, alpha: 1),
                              NSColor(srgbRed: 0xFF / 255.0, green: 0xC4 / 255.0, blue: 0x57 / 255.0, alpha: 1))       // #8B5100 / #FFC457
        /// 危险 / 失败的文字
        static let bad = dyn(NSColor(srgbRed: 0xB4 / 255.0, green: 0x23 / 255.0, blue: 0x18 / 255.0, alpha: 1),
                             NSColor(srgbRed: 0xFF / 255.0, green: 0x80 / 255.0, blue: 0x80 / 255.0, alpha: 1))        // #B42318 / #FF8080
        /// 选中行（selectionFill 上）的主字与副字
        static let onSelection = Color.white
        static let onSelectionSecondary = Color(nsColor: NSColor(srgbRed: 0xEE / 255.0, green: 0xEC / 255.0, blue: 0xFB / 255.0, alpha: 1))   // #EEECFB
        /// 把状态图形色换成对应的文字色；其他颜色原样返回（指标色本身已按文字验收）
        static func tone(_ c: Color) -> Color {
            if c == statusGood { return good }
            if c == statusWarn { return warn }
            if c == statusBad { return bad }
            if c == .secondary { return secondary }
            return c
        }
    }
    /// 承载白字的填充：列表选中行、操作面板选中项、主按钮。比品牌紫深一档，白字 6.44:1（品牌紫 accent 只做图形与焦点）
    static let selectionFill = Color(nsColor: NSColor(srgbRed: 0x58 / 255.0, green: 0x46 / 255.0, blue: 0xD6 / 255.0, alpha: 1))   // #5846D6

    // 字号（2.13）：标题 17 / 正文 13 / 说明 12；10–11 pt 只用于单位和时间，需在行尾注明（fontlint.sh 检查）
    static let fontSizes: [CGFloat] = [30, 22, 17, 13, 12.5, 12, 12, 12]
    static func title(_ w: Font.Weight = .semibold) -> Font { .system(size: 17, weight: w) }   // 令牌
    static func body(_ w: Font.Weight = .regular) -> Font { .system(size: 13, weight: w) }   // 令牌
    static func sub(_ w: Font.Weight = .regular) -> Font { .system(size: 12, weight: w) }   // 令牌
    static func cap(_ w: Font.Weight = .medium) -> Font { .system(size: 12, weight: w) }   // 令牌
    /// 数字：等宽，避免刷新时跳动
    static func num(_ size: CGFloat = 13, _ w: Font.Weight = .medium) -> Font { .system(size: size, weight: w, design: .rounded).monospacedDigit() }   // 令牌
    static func hero(compact: Bool = false) -> Font { num(compact ? 22 : 30, .semibold) }
    static func unit() -> Font { .system(size: 13, weight: .medium) }   // 令牌
    static func label() -> Font { .system(size: 12.5, weight: .semibold) }   // 令牌
    static func eyebrow() -> Font { .system(size: 12, weight: .semibold) }   // 令牌

    enum metric {
        static let cpu = dyn(NSColor(srgbRed: 0x0B / 255.0, green: 0x7D / 255.0, blue: 0x6E / 255.0, alpha: 1), NSColor(srgbRed: 0x5E / 255.0, green: 0xEA / 255.0, blue: 0xD4 / 255.0, alpha: 1))
        static let gpu = dyn(NSColor(srgbRed: 0x4F / 255.0, green: 0x46 / 255.0, blue: 0xE5 / 255.0, alpha: 1), NSColor(srgbRed: 0xA5 / 255.0, green: 0xB4 / 255.0, blue: 0xFC / 255.0, alpha: 1))
        static let memory = dyn(NSColor(srgbRed: 0xC0 / 255.0, green: 0x26 / 255.0, blue: 0x69 / 255.0, alpha: 1), NSColor(srgbRed: 0xF9 / 255.0, green: 0xA8 / 255.0, blue: 0xD4 / 255.0, alpha: 1))
        static let disk = dyn(NSColor(srgbRed: 0x03 / 255.0, green: 0x69 / 255.0, blue: 0xA1 / 255.0, alpha: 1), NSColor(srgbRed: 0x7D / 255.0, green: 0xD3 / 255.0, blue: 0xFC / 255.0, alpha: 1))
        static let network = dyn(NSColor(srgbRed: 0x0A / 255.0, green: 0x72 / 255.0, blue: 0x8A / 255.0, alpha: 1), NSColor(srgbRed: 0x67 / 255.0, green: 0xE8 / 255.0, blue: 0xF9 / 255.0, alpha: 1))
        static let battery = dyn(NSColor(srgbRed: 0x1E / 255.0, green: 0x7E / 255.0, blue: 0x38 / 255.0, alpha: 1), NSColor(srgbRed: 0x86 / 255.0, green: 0xEF / 255.0, blue: 0xAC / 255.0, alpha: 1))
        static let fan = dyn(NSColor(srgbRed: 0x52 / 255.0, green: 0x60 / 255.0, blue: 0x75 / 255.0, alpha: 1), NSColor(srgbRed: 0xC3 / 255.0, green: 0xC9 / 255.0, blue: 0xD9 / 255.0, alpha: 1))
    }

    // 2.32 高明度图形双轨色（专供 IconBadge、曲线 Spark、进度条 Bar，不受 4.5:1 小字约束压暗）
    enum graphic {
        static let accent = dyn(NSColor(srgbRed: 0x6E / 255.0, green: 0x5B / 255.0, blue: 0xFF / 255.0, alpha: 1), NSColor(srgbRed: 0x91 / 255.0, green: 0x82 / 255.0, blue: 0xFF / 255.0, alpha: 1))
        static let good = dyn(NSColor(srgbRed: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1), NSColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1))
        static let warn = dyn(NSColor(srgbRed: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1), NSColor(srgbRed: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0, alpha: 1))
        static let bad = dyn(NSColor(srgbRed: 0xF0 / 255.0, green: 0x44 / 255.0, blue: 0x38 / 255.0, alpha: 1), NSColor(srgbRed: 0xFB / 255.0, green: 0x71 / 255.0, blue: 0x85 / 255.0, alpha: 1))
        static let cpu = dyn(NSColor(srgbRed: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1), NSColor(srgbRed: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1))
        static let gpu = dyn(NSColor(srgbRed: 0x63 / 255.0, green: 0x66 / 255.0, blue: 0xF1 / 255.0, alpha: 1), NSColor(srgbRed: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0, alpha: 1))
        static let memory = dyn(NSColor(srgbRed: 0xEC / 255.0, green: 0x48 / 255.0, blue: 0x99 / 255.0, alpha: 1), NSColor(srgbRed: 0xF4 / 255.0, green: 0x72 / 255.0, blue: 0xB6 / 255.0, alpha: 1))
        static let disk = dyn(NSColor(srgbRed: 0x0E / 255.0, green: 0xA5 / 255.0, blue: 0xE9 / 255.0, alpha: 1), NSColor(srgbRed: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0, alpha: 1))
        static let network = dyn(NSColor(srgbRed: 0x06 / 255.0, green: 0xB6 / 255.0, blue: 0xD4 / 255.0, alpha: 1), NSColor(srgbRed: 0x22 / 255.0, green: 0xD3 / 255.0, blue: 0xEE / 255.0, alpha: 1))
        static let battery = dyn(NSColor(srgbRed: 0x22 / 255.0, green: 0xC5 / 255.0, blue: 0x5E / 255.0, alpha: 1), NSColor(srgbRed: 0x4A / 255.0, green: 0xDE / 255.0, blue: 0x80 / 255.0, alpha: 1))
        static let fan = dyn(NSColor(srgbRed: 0x64 / 255.0, green: 0x74 / 255.0, blue: 0x8B / 255.0, alpha: 1), NSColor(srgbRed: 0xA1 / 255.0, green: 0xA1 / 255.0, blue: 0xAA / 255.0, alpha: 1))
    }

    static func vivid(_ c: Color) -> Color {
        if c == statusGood { return graphic.good }
        if c == statusWarn { return graphic.warn }
        if c == statusBad { return graphic.bad }
        if c == metric.cpu { return graphic.cpu }
        if c == metric.gpu { return graphic.gpu }
        if c == metric.memory { return graphic.memory }
        if c == metric.disk { return graphic.disk }
        if c == metric.network { return graphic.network }
        if c == metric.battery { return graphic.battery }
        if c == metric.fan { return graphic.fan }
        if c == accent { return graphic.accent }
        return c
    }

    // Tone UI 克制动效：日常 ≤ 250ms，退出快于进入（160ms enter / 110ms exit）
    static let motionMicro: Double = 0.07
    static let motionExit: Double = 0.11
    static let motionFast: Double = 0.12
    static let motionSettle: Double = 0.12
    static let motionEnter: Double = 0.16
    static let motionPanel: Double = 0.20
    static let pressScale: CGFloat = 0.98
    static let breathe: Double = 2.4
    static let pulse: Double = 1.2
}

struct MetricStat: Equatable {
    let label: String
    let value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
}

@MainActor struct Unavailable: View {
    var reason: String
    var body: some View {
        Text("—").foregroundColor(DS.text.secondary)
            .overlay(alignment: .bottom) {
                Rectangle().fill(.clear).frame(height: 1)
                    .overlay(Path { path in path.move(to: .zero); path.addLine(to: CGPoint(x: 14, y: 0)) }
                        .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
            }
            .help(reason).accessibilityLabel("暂不可用，" + reason)
    }
}

/// 三层指标：标签、主值与可视化、二级读数。数据来自调用方，不自建采样器。
@MainActor struct MetricTile: View {
    let title: String
    let symbol: String
    let tint: Color
    var value: String?
    var unit = ""
    var note = ""
    var series: [Double] = []
    var maxValue: Double? = nil
    var fraction: Double? = nil
    var stats: [MetricStat] = []
    var unavailableReason = "当前系统没有提供此读数"
    var valueColor: Color = .primary
    var textValue = false
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(DS.label()).accessibilityHidden(true)
                Text(title).font(DS.label()).contrastTarget("tile.title")
                Spacer(minLength: 2)
                if !note.isEmpty { Text(note).font(DS.cap()).foregroundColor(DS.text.secondary).lineLimit(1).help(note).contrastTarget("tile.note") }
            }.foregroundColor(tint)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let value {
                    Text(value).font(textValue ? DS.title() : DS.hero(compact: compact))
                        .foregroundColor(valueColor).lineLimit(1).minimumScaleFactor(0.7).contrastTarget("tile.value", .largeText)
                } else {
                    Unavailable(reason: unavailableReason).font(DS.hero(compact: compact))
                }
                if !unit.isEmpty { Text(unit).font(DS.unit()).foregroundColor(DS.text.secondary).contrastTarget("tile.unit") }
                Spacer(minLength: 0)
            }
            if !compact {
                Group {
                    if !series.isEmpty {
                        Spark(values: series, color: tint, maxValue: maxValue)
                    } else if let fraction {
                        Bar(frac: fraction, color: tint, height: 4).frame(maxHeight: .infinity)
                    } else {
                        Color.clear
                    }
                }.frame(height: 22)
                    .padding(.horizontal, series.isEmpty ? 0 : -DS.cardPadding)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 3) {
                ForEach(Array(stats.prefix(compact ? 1 : 2).enumerated()), id: \.offset) { _, stat in
                    HStack(spacing: 6) {
                        Text(stat.label).foregroundColor(DS.text.secondary).contrastTarget("tile.stat")
                        Spacer(minLength: 2)
                        Text(stat.value).monospacedDigit().foregroundColor(.primary).contrastTarget("tile.stat")
                    }.font(DS.cap()).lineLimit(1).minimumScaleFactor(0.8).help(stat.label + "：" + stat.value)
                }
            }
        }
        .padding(DS.cardPadding)
        .frame(maxWidth: .infinity, minHeight: compact ? 98 : 154, maxHeight: compact ? 98 : 154, alignment: .topLeading)
        .card()
        .clipShape(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([title, value.map { $0 + unit } ?? "暂不可用：" + unavailableReason, note]
            + stats.map { $0.label + "：" + $0.value }).filter { !$0.isEmpty }.joined(separator: "，"))
    }
}

@MainActor struct SubStats: View {
    let items: [MetricStat]
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(DS.separator).frame(width: 1, height: 28) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.label).font(DS.eyebrow()).tracking(0.3).foregroundColor(DS.text.secondary).contrastTarget("stat.label")
                    Text(item.value).font(DS.num()).lineLimit(1).minimumScaleFactor(0.8).contrastTarget("stat.value")
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
            }
        }
    }
}

@MainActor struct KPIStrip: View {
    let items: [MetricStat]
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(DS.separator).frame(width: 1, height: 29) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label).font(DS.eyebrow()).tracking(0.3).foregroundColor(DS.text.secondary).contrastTarget("kpi.label")
                    Text(item.value).font(DS.body(.medium)).lineLimit(1).minimumScaleFactor(0.75).help(item.value).contrastTarget("kpi.value")
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("metric.kpis")
    }
}

@MainActor struct StatusPill: View {
    let title: String
    var tint: Color = accent
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 5, height: 5).accessibilityHidden(true)
            Text(title).font(DS.cap(.medium)).lineLimit(1).contrastTarget("pill.status")
        }.padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.055)))
            .accessibilityElement(children: .combine)
    }
}

struct BarListItem {
    let name: String
    let value: String
    let fraction: Double
}

@MainActor struct BarList: View {
    let items: [BarListItem]
    var tint: Color = DS.metric.network
    var body: some View {
        VStack(spacing: 10) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(spacing: 4) {
                    HStack {
                        Text(item.name).font(DS.sub()).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(item.value).font(DS.num(12)).lineLimit(1)
                    }
                    Bar(frac: item.fraction, color: tint, height: 3).accessibilityHidden(true)
                }.accessibilityElement(children: .ignore).accessibilityLabel(item.name + "，" + item.value)
            }
        }
    }
}

@MainActor struct InlineSegment<Value: Hashable>: View {
    let items: [(String, Value)]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button { selection = item.1 } label: {
                    Text(item.0).font(DS.cap(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
                        .foregroundColor(selection == item.1 ? .primary : DS.text.secondary)
                        .background(RoundedRectangle(cornerRadius: DS.r.control).fill(selection == item.1 ? DS.card : .clear))
                        .contrastTarget(selection == item.1 ? "segment.on" : "segment.off")
                }.buttonStyle(.plain).accessibilityAddTraits(selection == item.1 ? .isSelected : [])
            }
        }.padding(2).background(RoundedRectangle(cornerRadius: DS.r.control).fill(Color.primary.opacity(0.04)))
    }
}

@MainActor struct Footnote: View {
    let text: String
    var body: some View {
        Text(text).font(DS.cap(.regular)).foregroundColor(DS.text.secondary)
            .fixedSize(horizontal: false, vertical: true).contrastTarget("footnote").frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 毛玻璃
/// 主窗口/侧栏/面板的毛玻璃底。离屏截图时 NSVisualEffectView 会拍成空白，
/// 测试模式退回实色，保证截图基准与对比度检查仍然有效。
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material; v.blendingMode = blending
        v.state = .followsWindowActiveState; v.isEmphasized = false
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material; v.blendingMode = blending
    }
}

/// Tone UI 诚实实色表面（Honest Surfaces）：主工作区、侧栏、底栏统一使用实色令牌，避免桌面透色干扰对比度与 WindowServer 合成；仅浮层按需传 translucent = true。
struct Vibrancy: View {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var solid: Color = DS.window
    var translucent = false
    var body: some View {
        if translucent && !MOTests.active { VisualEffect(material: material) } else { solid }
    }
}

// MARK: - 图标：Tone UI 奥卡姆剃刀（默认去掉彩色方框 Chrome，用克制净色 SF Symbol；仅大尺寸空状态保留轻量柔底）
struct IconBadge: View {
    @Environment(\.colorScheme) private var scheme
    let symbol: String
    var tint: Color = accent
    var size: CGFloat = DS.Icon.badge
    var selected = false
    var boxed: Bool? = nil
    var body: some View {
        let v = DS.vivid(tint)
        let showBox = boxed ?? (size >= DS.Icon.hero)
        if showBox {
            let bgAlpha = scheme == .dark ? 0.18 : 0.11
            let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            shape
                .fill(selected ? AnyShapeStyle(Color.white.opacity(0.22)) : AnyShapeStyle(v.opacity(bgAlpha)))
                .frame(width: size, height: size)
                .overlay(Image(systemName: symbol)
                    .font(.system(size: size * 0.52, weight: .medium))   // 图标：随尺寸计算
                    .foregroundColor(selected ? .white : v))
                .accessibilityHidden(true)
        } else {
            Image(systemName: symbol)
                .font(.system(size: max(13, size * 0.64), weight: .medium))   // 图标：随容器尺寸计算
                .foregroundColor(selected ? .white : (tint == accent ? DS.text.secondary : v))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// 侧栏品牌图标：直接使用真实 AppIcon，与 Dock 图标保持 100% 一致
struct AppBrandIcon: View {
    var size: CGFloat = 28
    var body: some View {
        if let app = NSApp, let img = app.applicationIconImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .accessibilityHidden(true)
        } else {
            IconBadge(symbol: "speedometer", tint: accent, size: size)
        }
    }
}

/// 有 App 图标就用图标，没有就用彩色小方块
struct RowIcon: View {
    let icon: NSImage?; let symbol: String; var tint: Color = accent; var size: CGFloat = 22; var selected = false
    var body: some View {
        if let i = icon {
            Image(nsImage: i).resizable().frame(width: size, height: size)
        } else {
            IconBadge(symbol: symbol, tint: tint, size: size, selected: selected)
        }
    }
}

// MARK: - 快捷键提示（去多余外框，靠轻底色区分）
struct Kbd: View {
    let text: String
    var on: Bool = false
    var body: some View {
        Text(text)
            .font(DS.cap(.medium))
            .foregroundColor(on ? DS.text.onSelectionSecondary : DS.text.secondary)
            .contrastTarget(on ? "kbd.on" : "kbd")
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                .fill(on ? Color.white.opacity(0.18) : Color.primary.opacity(0.055)))
    }
}

// MARK: - 列表行
/// Raycast 式列表行：44pt 高、左侧小方块图标、右侧快捷键/数值；选中时整行品牌紫 + 白字
struct ListRow<Trailing: View>: View {
    let icon: NSImage?
    let symbol: String
    var tint: Color = accent
    let title: String
    var subtitle: String = ""
    var selected = false
    var compact = false
    var action: (() -> Void)? = nil
    @ViewBuilder var trailing: Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            RowIcon(icon: icon, symbol: symbol, tint: tint, size: compact ? 18 : 22, selected: selected)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(DS.body(selected ? .medium : .regular))
                    .foregroundColor(selected ? DS.text.onSelection : .primary).lineLimit(1)
                    .contrastTarget(selected ? "listrow.title.selected" : "listrow.title")
                if !subtitle.isEmpty {
                    Text(subtitle).font(DS.sub())
                        .foregroundColor(selected ? DS.text.onSelectionSecondary : DS.text.secondary).lineLimit(1)
                        .contrastTarget(selected ? "listrow.sub.selected" : "listrow.sub")
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? 32 : 44)
        .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
            .fill(selected ? AnyShapeStyle(DS.selectionFill) : (hovering ? AnyShapeStyle(DS.hover) : AnyShapeStyle(Color.clear))))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { action?() }
    }
}

extension ListRow where Trailing == EmptyView {
    init(icon: NSImage?, symbol: String, tint: Color = accent, title: String, subtitle: String = "",
         selected: Bool = false, compact: Bool = false, action: (() -> Void)? = nil) {
        self.init(icon: icon, symbol: symbol, tint: tint, title: title, subtitle: subtitle,
                  selected: selected, compact: compact, action: action) { EmptyView() }
    }
}

/// 分区标题
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(DS.cap(.semibold)).foregroundColor(DS.text.secondary).contrastTarget("section.label")
            .textCase(nil).padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(DS.separator).frame(height: 1) }
}

// MARK: - 页面标题
struct PageHeader<Trailing: View>: View {
    let title: String
    var sub: String = ""
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DS.title()).contrastTarget("page.title", .largeText)
                if !sub.isEmpty { Text(sub).font(DS.sub()).foregroundColor(DS.text.secondary).contrastTarget("page.sub") }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, sub: String = "") { self.init(title: title, sub: sub) { EmptyView() } }
}

// MARK: - Toast
struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let symbol: String
    let tint: Color
}

@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()
    @Published var current: ToastMessage?
    private var work: DispatchWorkItem?
    func show(_ text: String, symbol: String = "checkmark.circle.fill", tint: Color = good) {
        work?.cancel()
        let msg = ToastMessage(text: text, symbol: symbol, tint: tint)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduce ? nil : .easeOut(duration: DS.motionEnter)) { current = msg }
        let w = DispatchWorkItem { [weak self] in
            withAnimation(reduce ? nil : .easeIn(duration: DS.motionExit)) { self?.current = nil }
        }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: w)
    }
}

struct ToastHost: View {
    @ObservedObject var center = ToastCenter.shared
    var body: some View {
        VStack {
            Spacer()
            if let t = center.current {
                HStack(spacing: 8) {
                    Image(systemName: t.symbol).font(DS.body(.medium)).foregroundColor(t.tint)
                    Text(t.text).font(DS.body(.medium))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).strokeBorder(DS.borderStrong, lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.bottom, 52)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("toast")
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 搜索框
struct SearchField: View {
    @Binding var text: String
    var placeholder = "搜索页面、操作或进程"
    var autoFocus = false
    @FocusState private var focused: Bool
    var onSubmit: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(DS.body()).foregroundColor(DS.text.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain).font(DS.body())
                .focused($focused)
                .onSubmit { onSubmit?() }
                .accessibilityIdentifier("search.field")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(DS.sub()) }
                    .buttonStyle(.plain).foregroundColor(DS.text.secondary)
            }
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).fill(DS.card))
        .overlay(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
            .strokeBorder(focused ? accent.opacity(0.8) : DS.border, lineWidth: 1))
        .toneFocusRing(focused: focused, cornerRadius: DS.r.control)
        .onAppear { if autoFocus { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true } } }
    }
}

/// Tone UI 双环键盘焦点（2px 间隙 + 2px 焦点外环）
extension View {
    func toneFocusRing(focused: Bool, cornerRadius: CGFloat = DS.r.control) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                .stroke(accent.opacity(focused ? 0.35 : 0), lineWidth: 2)
                .padding(-2.5)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - 空状态
struct EmptyState: View {
    let symbol: String; let title: String; var sub: String = ""
    var body: some View {
        VStack(spacing: 6) {
            IconBadge(symbol: symbol, tint: good, size: DS.Icon.hero)
            Text(title).font(DS.body(.medium)).contrastTarget("empty.title")
            if !sub.isEmpty { Text(sub).font(DS.sub()).foregroundColor(DS.text.secondary).contrastTarget("empty.sub") }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 2.23 原生分组列表与标准控件行（方案三：macOS 系统设置 × BetterDisplay 风格）
struct InsetGroup<Content: View>: View {
    let title: String?
    let sub: String?
    @ViewBuilder let content: Content
    init(title: String? = nil, sub: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.sub = sub; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DS.body(.semibold))
                    if let sub, !sub.isEmpty {
                        Text(sub).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.horizontal, 2)
            }
            VStack(spacing: 1) { content }.padding(6).card()
        }
    }
}

struct SettingRow<Trailing: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let sub: String
    @ViewBuilder let trailing: Trailing
    init(symbol: String, tint: Color = accent, title: String, sub: String = "", @ViewBuilder trailing: () -> Trailing) {
        self.symbol = symbol; self.tint = tint; self.title = title; self.sub = sub; self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, tint: tint, size: DS.Icon.badge)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(DS.body(.medium))
                if !sub.isEmpty {
                    Text(sub).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            trailing
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
    }
}
