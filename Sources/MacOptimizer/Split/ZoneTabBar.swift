// 2.19：叠放区底部的标签条。点一下只把对应窗口提到前面。
// 测试里不弹出真正的浮层，避免抢走界面测试的前台。
import AppKit
import SwiftUI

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
                    .accessibilityIdentifier("zone.tab.\(tab.windowID)")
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

enum ZoneTabOverlay {
    static var sink: (([ZoneStack]) -> Void)?
    private static var panels: [String: NSPanel] = [:]
    private static var lastShown: [ZoneStack]?

    static func show(_ stacks: [ZoneStack]) {
        if let sink { sink(stacks); return }
        if MOTests.active { return }
        if lastShown == stacks { return }
        lastShown = stacks
        let keep = Set(stacks.map(\.id))
        for (key, panel) in panels where !keep.contains(key) {
            panel.orderOut(nil)
            panels[key] = nil
        }
        let height = SplitController.shared.screens.primaryHeight
        for stack in stacks where stack.tabs.count >= 2 {
            let frame = SplitLayout.fromAX(ZoneTabLayout.bar(in: stack.rect), primaryHeight: height)
            let panel = panels[stack.id] ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panels[stack.id] = panel
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            let stackID = stack.id
            panel.contentView = NSHostingView(rootView: ZoneTabBarView(stack: stack) { id in
                _ = WorkController.shared.selectTab(id, in: stackID)
            })
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
        }
    }
}
