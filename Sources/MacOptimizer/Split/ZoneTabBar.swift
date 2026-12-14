// 2.19.2：叠放区左侧的竖排图标。平时藏着，指针到了左缘才滑出来。
// 点一下只把对应窗口提到前面。测试里不弹出真正的浮层，避免抢走界面测试的前台。
import AppKit
import SwiftUI

struct ZoneRailView: View {
    var stack: ZoneStack
    var onSelect: (UInt32) -> Void

    var body: some View {
        VStack(spacing: ZoneRailLayout.iconSpacing) {
            ForEach(stack.tabs) { tab in
                let selected = tab.windowID == stack.selectedID
                Button { onSelect(tab.windowID) } label: {
                    Image(nsImage: ZoneAppIcon.image(appKey: tab.appKey))
                        .resizable()
                        .frame(width: ZoneRailLayout.icon, height: ZoneRailLayout.icon)
                        .frame(width: ZoneRailLayout.hit, height: ZoneRailLayout.hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                    .fill(selected ? DS.selectionFill : Color.clear))
                .overlay(alignment: .leading) {
                    if selected {
                        Capsule().fill(.white)
                            .frame(width: 3, height: 16)
                            .padding(.leading, 3)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("zone.tab.\(tab.windowID)")
                .accessibilityLabel(tab.label(en: L.en))
                .contrastTarget(selected ? "zone.tab.\(tab.windowID).on" : "zone.tab.\(tab.windowID)")
            }
        }
        .padding(ZoneRailLayout.edgeInset)
        .frame(width: ZoneRailLayout.width)
        // 浮层下面可能是任意窗口，用不透明底色保持选中标记清晰。
        .background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(DS.raised))
        .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous)
            .strokeBorder(DS.borderStrong, lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("zone.rail.\(stack.id)")
    }
}

/// 截图仍用 2.19 的横排文字条，避免改基准图。正式界面用上面的竖排图标。
struct ZoneTabBarView: View {
    var stack: ZoneStack
    var onSelect: (UInt32) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(stack.tabs) { tab in
                let on = tab.windowID == stack.selectedID
                Button(tab.label(en: L.en)) { onSelect(tab.windowID) }
                    .buttonStyle(.plain)
                    .font(DS.sub(on ? .medium : .regular))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .foregroundColor(on ? Color.primary : DS.text.secondary)
                    .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous)
                        .fill(on ? Color.primary.opacity(0.07) : Color.primary.opacity(0.04)))
                    .accessibilityIdentifier("zone.tab.sample.\(tab.windowID)")
                    .accessibilityLabel(tab.label(en: L.en))
                    .contrastTarget(on ? "zone.tab.\(tab.windowID).on" : "zone.tab.\(tab.windowID)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(height: ZoneTabLayout.height)
        .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).fill(Color.primary.opacity(0.04)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("zone.tabbar.\(stack.id)")
    }
}

private final class ZoneRailModel: ObservableObject {
    @Published var stack: ZoneStack
    var onSelect: (UInt32) -> Void
    init(stack: ZoneStack, onSelect: @escaping (UInt32) -> Void) {
        self.stack = stack
        self.onSelect = onSelect
    }
}

private struct ZoneRailHostView: View {
    @ObservedObject var model: ZoneRailModel
    var body: some View {
        ZoneRailView(stack: model.stack, onSelect: model.onSelect)
    }
}

@MainActor
enum ZoneTabOverlay {
    static var sink: (([ZoneStack]) -> Void)?
    private static var panels: [String: NSPanel] = [:]
    private static var models: [String: ZoneRailModel] = [:]
    private static var lastShown: [ZoneStack]?
    private static var lastRevealed: String?

    /// revealed 为空时图标条都藏着。只有指针停在某个区的左缘，那一条才滑出来。
    static func show(_ stacks: [ZoneStack], revealed: String? = nil) {
        if let sink { sink(stacks); return }
        if MOTests.active { return }
        if lastShown == stacks && lastRevealed == revealed { return }
        lastShown = stacks
        lastRevealed = revealed
        let keep = Set(stacks.map(\.id))
        for (key, panel) in panels where !keep.contains(key) {
            panel.orderOut(nil)
            panels[key] = nil
            models[key] = nil
        }
        let height = SplitController.shared.screens.primaryHeight
        for stack in stacks where stack.tabs.count >= 2 {
            guard stack.id == revealed else {
                panels[stack.id]?.orderOut(nil)
                continue
            }
            let frame = SplitLayout.fromAX(ZoneRailLayout.rail(in: stack.rect, tabCount: stack.tabs.count), primaryHeight: height)
            let stackID = stack.id
            let panel: NSPanel
            if let existing = panels[stackID], let model = models[stackID] {
                panel = existing
                model.stack = stack
            } else {
                let created = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                created.level = .floating
                created.isOpaque = false
                created.backgroundColor = .clear
                created.hasShadow = true
                created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                created.hidesOnDeactivate = false
                let model = ZoneRailModel(stack: stack) { id in
                    _ = WorkController.shared.selectTab(id, in: stackID)
                }
                let hosting = NSHostingView(rootView: ZoneRailHostView(model: model))
                hosting.frame = NSRect(origin: .zero, size: frame.size)
                hosting.autoresizingMask = [.width, .height]
                created.contentView = hosting
                panels[stackID] = created
                models[stackID] = model
                panel = created
            }
            let samePlace = panel.isVisible && abs(panel.frame.minX - frame.minX) < 0.5 && abs(panel.frame.minY - frame.minY) < 0.5
                && abs(panel.frame.width - frame.width) < 0.5 && abs(panel.frame.height - frame.height) < 0.5
            if samePlace {
                panel.setFrame(frame, display: true)
                continue
            }
            let hidden = frame.offsetBy(dx: -frame.width - 8, dy: 0)
            if !panel.isVisible {
                panel.alphaValue = 0
                panel.setFrame(hidden, display: false)
            }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
                panel.animator().setFrame(frame, display: true)
            }
        }
    }
}
