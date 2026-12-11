// 2.24.0：一键工作场景（方案二：外接带鱼屏办公 / 外出离电续航 / 会议专注模式）。
// 只联动本应用自己的开关（常亮、接显示器模式、充电上限、系统提醒），不启动也不退出第三方应用，所有切换可一步撤销。
import SwiftUI

enum WorkSceneID: String, CaseIterable, Codable, Identifiable {
    case ultrawide, battery, focus
    var id: String { rawValue }

    var title: String {
        switch self {
        case .ultrawide: return "外接带鱼屏办公"
        case .battery: return "外出离电续航"
        case .focus: return "会议专注模式"
        }
    }

    var subtitle: String {
        switch self {
        case .ultrawide: return "息屏不断网 + 限充 80%"
        case .battery: return "关闭常亮，减少唤醒"
        case .focus: return "保持常亮 + 静默提醒"
        }
    }

    var symbol: String {
        switch self {
        case .ultrawide: return "display"
        case .battery: return "battery.75"
        case .focus: return "moon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .ultrawide: return accent
        case .battery: return good
        case .focus: return warn
        }
    }

    var keepAwake: Bool? {
        switch self {
        case .ultrawide: return false
        case .battery: return false
        case .focus: return true
        }
    }

    var dockMode: Bool? {
        switch self {
        case .ultrawide: return true
        case .battery: return false
        case .focus: return nil
        }
    }

    var chargeLimit: Int? {
        self == .ultrawide ? 80 : nil
    }

    var alertsEnabled: Bool? {
        self == .focus ? false : nil
    }
}

struct WorkSceneUndo: Equatable {
    let scene: WorkSceneID
    let keepAwake: Bool
    let dockMode: Bool
    let alertsEnabled: Bool
}

@MainActor
final class WorkSceneStore: ObservableObject {
    static let shared = WorkSceneStore()
    @Published private(set) var active: WorkSceneID?
    @Published private(set) var lastNote = ""
    @Published private(set) var undoSnapshot: WorkSceneUndo?

    var keepAwakeProvider: () -> KeepAwake = { .shared }
    var dockProvider: () -> DockMode = { .shared }
    var v19Provider: () -> V19Store = { .shared }
    var chargeProvider: () -> ChargeClient = { .shared }

    @discardableResult
    func apply(_ id: WorkSceneID) -> String {
        let ka = keepAwakeProvider(), dock = dockProvider(), v19 = v19Provider(), charge = chargeProvider()
        undoSnapshot = WorkSceneUndo(scene: id, keepAwake: ka.on, dockMode: dock.enabled, alertsEnabled: v19.settings.alertsOn)
        var applied: [String] = []
        if let wantAwake = id.keepAwake, wantAwake != ka.on {
            ka.toggle()
            applied.append(wantAwake ? "常亮已开" : "常亮已关")
        }
        if let wantDock = id.dockMode, wantDock != dock.enabled {
            dock.setEnabled(wantDock)
            applied.append(wantDock ? "接显示器模式已开" : "接显示器模式已关")
        }
        if let wantAlerts = id.alertsEnabled, wantAlerts != v19.settings.alertsOn {
            v19.setAlertsEnabled(wantAlerts)
            applied.append(wantAlerts ? "系统提醒已开" : "系统提醒已静音")
        }
        if let limit = id.chargeLimit, charge.phase == .ready {
            charge.setLimit(limit, enabled: true)
            applied.append("充电上限 \(limit)%")
        }
        active = id
        let detail = applied.isEmpty ? "当前开关已符合该场景" : applied.joined(separator: " · ")
        lastNote = "已切换「\(id.title)」：\(detail)"
        ToastCenter.shared.show(lastNote, symbol: id.symbol, tint: id.tint)
        return lastNote
    }

    @discardableResult
    func undo() -> String {
        guard let snap = undoSnapshot else { return "" }
        let ka = keepAwakeProvider(), dock = dockProvider(), v19 = v19Provider()
        if ka.on != snap.keepAwake { ka.toggle() }
        if dock.enabled != snap.dockMode { dock.setEnabled(snap.dockMode) }
        if v19.settings.alertsOn != snap.alertsEnabled { v19.setAlertsEnabled(snap.alertsEnabled) }
        undoSnapshot = nil
        active = nil
        lastNote = "已撤销「\(snap.scene.title)」的开关调整"
        ToastCenter.shared.show(lastNote, symbol: "arrow.uturn.backward", tint: accent)
        return lastNote
    }

    func commandItems(_ q: String = "") -> [CmdItem] {
        var items: [CmdItem] = []
        for scene in WorkSceneID.allCases {
            let hay = "场景 工作场景 \(scene.title) \(scene.subtitle)"
            guard q.isEmpty || CmdIndex.matches(q, hay) else { continue }
            items.append(CmdItem(
                id: "scene.\(scene.rawValue)",
                kind: .action,
                title: "切换场景：\(scene.title)",
                subtitle: scene.subtitle + "（可撤销，不退出第三方应用）",
                symbol: scene.symbol,
                tint: scene.tint,
                actions: [CmdAction(title: "切换场景", hint: "↵") { _ = WorkSceneStore.shared.apply(scene) }]
            ))
        }
        if let snap = undoSnapshot,
           q.isEmpty || CmdIndex.matches(q, "撤销 场景 工作场景 \(snap.scene.title)") {
            items.append(CmdItem(
                id: "scene.undo",
                kind: .action,
                title: "撤销工作场景：\(snap.scene.title)",
                subtitle: "恢复切换前的常亮、接显示器与提醒开关",
                symbol: "arrow.uturn.backward",
                tint: accent,
                actions: [CmdAction(title: "撤销切换", hint: "↵") { _ = WorkSceneStore.shared.undo() }]
            ))
        }
        return items
    }
}

struct WorkScenesStrip: View {
    @ObservedObject var store = WorkSceneStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("一键工作场景").font(DS.body(.semibold))
                Text(store.lastNote.isEmpty ? "联动本应用开关，可随时撤销" : store.lastNote)
                    .font(DS.sub()).foregroundColor(store.active != nil ? DS.text.tone(store.active!.tint) : DS.text.secondary)
                    .lineLimit(1)
                Spacer()
                if store.undoSnapshot != nil {
                    Button("撤销切换") { _ = store.undo() }
                        .buttonStyle(PillButton(filled: false))
                        .accessibilityIdentifier("scene.undo")
                }
            }
            HStack(spacing: DS.cardGap) {
                ForEach(WorkSceneID.allCases) { scene in
                    let on = store.active == scene
                    Button { _ = store.apply(scene) } label: {
                        HStack(spacing: 8) {
                            IconBadge(symbol: scene.symbol, tint: scene.tint, size: DS.Icon.badge, selected: on)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(scene.title).font(DS.body(.medium))
                                    .foregroundColor(on ? DS.text.onSelection : .primary)
                                    .lineLimit(1)
                                Text(scene.subtitle).font(DS.sub())
                                    .foregroundColor(on ? DS.text.onSelectionSecondary : DS.text.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(on ? DS.selectionFill : DS.card))
                        .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).strokeBorder(on ? DS.selectionFill : DS.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("scene.\(scene.rawValue)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("overview.scenes")
    }
}
