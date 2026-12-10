// 2.18 工作模式与应用默认分区的界面。放在桌面分区页里，摘要以下可滚动。
// 恢复和应用都先出预览；确认前不移动窗口。不启动应用，不退出应用。
import SwiftUI

// MARK: - 分区页上的两块

struct WorkFeatures: View {
    @ObservedObject var work = WorkController.shared
    /// 父视图传进来的屏幕。屏幕列表换成另一套之后，这个值可能还指着已经不在的那块。
    let requested: SplitDisplay
    init(display: SplitDisplay) { requested = display }
    /// 每次绘制都对一下当前屏幕列表：还在就用它，不在就用现在的第一块。分区比例跟着这块屏幕走。
    private var display: SplitDisplay {
        let all = work.screensProvider().displays
        if let match = all.first(where: { $0.uuid == requested.uuid }) { return match }
        return all.first ?? requested
    }
    var body: some View {
        let _ = work.revision
        VStack(alignment: .leading, spacing: 14) {
            workMode
            zones
        }
        .onAppear { work.refresh() }
    }

    private var workMode: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: L.text("工作模式", "Work Mode"))
            Text(L.text("把当前选中的窗口位置和大小存下来。恢复前先看预览；屏幕或应用变了，能放的照放，跳过的每一项都会写明原因。不会启动应用，也不会退出任何应用。",
                        "Save the position and size of the windows you select. Restore shows a preview first. If the displays or apps have changed, what still fits is restored and each skip says why. No app is launched or quit."))
                .font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
            if work.windows.isEmpty {
                StateLine(kind: .empty, text: L.text("当前没有可保存的窗口", "No open windows to save"),
                          detail: L.text("只列出已经打开的普通窗口。不会为了保存去启动应用。", "Only open standard windows are listed. No app is launched in order to save a layout."),
                          id: "work.empty")
            } else {
                ForEach(work.windows) { w in
                    Button { work.toggle(w.id) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: work.selected.contains(w.id) ? "checkmark.square.fill" : "square").foregroundColor(accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(w.appName).font(DS.body()).foregroundColor(.primary).lineLimit(1)
                                Text(w.title.isEmpty ? L.text("无标题", "No title") : w.title).font(DS.sub()).foregroundColor(DS.text.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("work.win.\(w.id)")
                    .accessibilityLabel(L.text("选择 \(w.appName) \(w.title)", "Select \(w.appName) \(w.title)"))
                }
            }
            HStack(spacing: 8) {
                TextField(L.text("工作模式名称", "Work mode name"), text: $work.draftName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("work.name")
                    .accessibilityLabel(L.text("工作模式名称", "Work mode name"))
                Button(L.text("保存选中窗口", "Save selected windows")) { _ = work.saveSelected() }
                    .accessibilityIdentifier("work.save")
                Button(L.text("刷新", "Refresh")) { work.refresh() }
                    .accessibilityIdentifier("work.refresh")
            }
            if !work.undoLayoutLabel.isEmpty {
                Button(work.undoLayoutLabel) { _ = work.undoLayoutEdit() }
                    .accessibilityIdentifier("work.undoEdit")
            }
            if work.store.layouts().isEmpty {
                StateLine(kind: .empty, text: L.text("还没有保存的工作模式", "No saved work modes"),
                          detail: L.text("选中窗口并命名后即可保存。", "Select windows, name the layout, then save."),
                          id: "work.none")
            } else {
                ForEach(work.store.layouts()) { layout in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(layout.name).font(DS.body()).lineLimit(1)
                            Text(L.text("\(layout.windows.count) 个窗口", "\(layout.windows.count) windows")).font(DS.sub()).foregroundColor(DS.text.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(L.text("预览恢复", "Preview restore")) { _ = work.stageRestore(layout.id) }
                            .accessibilityIdentifier("work.preview.\(layout.id.uuidString)")
                        Button(L.text("重命名", "Rename")) { _ = work.rename(layout.id, to: work.draftName) }
                            .accessibilityIdentifier("work.rename.\(layout.id.uuidString)")
                        Button(L.text("删除", "Delete")) { _ = work.deleteLayout(layout.id) }
                            .accessibilityIdentifier("work.delete.\(layout.id.uuidString)")
                    }
                }
            }
            if let plan = work.restorePlan {
                previewBox(title: L.text("恢复预览 · \(plan.layoutName)", "Restore preview · \(plan.layoutName)"), note: work.notice, id: "work.notice") {
                    ForEach(Array(plan.steps.enumerated()), id: \.offset) { i, step in
                        stepLine(Self.stepText(step), "work.step.\(i)")
                    }
                    HStack(spacing: 8) {
                        Button(L.text("恢复这些窗口", "Restore these windows")) { _ = work.confirmRestore() }
                            .disabled(plan.movable == 0)
                            .accessibilityIdentifier("work.confirm")
                        Button(L.text("取消", "Cancel")) { work.cancelRestore() }
                            .accessibilityIdentifier("work.cancel")
                    }
                }
            } else if !work.notice.isEmpty {
                Text(work.notice).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("work.notice")
            }
            if !work.undoMoveLabel.isEmpty {
                Button(work.undoMoveLabel) { _ = work.undoMove() }
                    .accessibilityIdentifier("work.undo")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.section")
    }

    private var zones: some View {
        let weights = work.prefsProvider().weights(display.uuid)
        let rows = work.prefsProvider().rowPercents(display.uuid)
        let names = weights.map { SplitNames.names(columns: SplitNames.columns(weights: $0), rows: rows) } ?? []
        let savedZones = work.zoneStore.forDisplay(display.uuid)
        let assigned = Dictionary(savedZones.filter { if case .front = $0.role { return true }; return false }.map { ($0.appKey, $0) }, uniquingKeysWith: { _, latest in latest })
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: L.text("应用默认分区", "Default app zones"))
            Text(L.text("把常用应用指定到一个区。例如浏览器放左侧或中间，微信放右侧；右栏已上下拆分时，可以分别放上半区和下半区。同一个应用的多扇窗口可以分别指定。再放进已有窗口的区时会叠在一起，移到区的左缘可以用竖排图标切换。" + ZoneTabCopy.auto(en: false) + "不会启动没打开的应用，也不会退出任何应用。",
                        "Assign an app to one zone. Browsers can go on the left or in the middle, and WeChat on the right. If the right column is split, the upper and lower halves can be assigned separately. Extra windows of the same app can each get a zone. Dropping another window into an occupied zone stacks them, and moving to the left edge of the zone shows a vertical icon rail. " + ZoneTabCopy.auto(en: true) + " Apps that are not open are not launched, and no app is quit."))
                .font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
            if weights == nil || names.isEmpty {
                StateLine(kind: .unknown, text: L.text("这块屏幕还没选分区", "This display has no split layout yet"),
                          detail: L.text("先选模板或自定义比例，再指定应用默认区。", "Choose a template or custom ratios before assigning apps."),
                          id: "zone.nolayout")
            }
            ForEach(work.appRows(on: display), id: \.key) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Button { work.pickedApp = row.key } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.name).font(DS.body()).foregroundColor(.primary).lineLimit(1)
                                Text(zoneSubtitle(row, assigned[row.key], names: names)).font(DS.sub()).foregroundColor(DS.text.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if work.pickedApp == row.key { Image(systemName: "checkmark").foregroundColor(accent) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("zone.row.\(row.key)")
                    .accessibilityLabel(L.text("\(row.name) 的默认分区", "Default zone for \(row.name)"))
                    if work.pickedApp == row.key, !names.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            // 第二扇窗口放在分区按钮前面，并滚到详情区顶部。桌面分区页很长，展开后的控件若留在可视区域下面，辅助功能树里就没有它们。
                            roleRows(row, names: names, rows: rows, weights: weights)
                            ForEach(names.indices, id: \.self) { i in
                                Button(names[i]) {
                                    guard let weights, let address = AppZonePlanner.address(index: i, columns: weights.count, rows: rows) else { return }
                                    _ = work.assign(appKey: row.key, name: row.name, display: display, column: address.column, half: address.half)
                                }
                                .accessibilityIdentifier("zone.pick.\(i)")
                                .accessibilityLabel(names[i])
                            }
                            Button(L.text("取消指定", "Clear assignment")) { _ = work.clearAssignment(appKey: row.key, displayUUID: display.uuid) }
                                .accessibilityIdentifier("zone.clear")
                        }
                        .id("zone.expand.\(row.key)")
                        .pageScrollTo("zone.expand.\(row.key)", token: 1)
                    }
                }
            }
            Button(work.showSuggestions ? L.text("收起常用应用", "Hide common apps") : L.text("常用应用", "Common apps")) { work.showSuggestions.toggle() }
                .accessibilityIdentifier("zone.more")
            HStack(spacing: 8) {
                Button(L.text("预览并准备应用", "Preview placement")) { _ = work.stageZones(displayUUID: display.uuid) }
                    .accessibilityIdentifier("zone.apply")
                if !work.undoZoneEditLabel.isEmpty {
                    Button(work.undoZoneEditLabel) { _ = work.undoZoneEdit() }
                        .accessibilityIdentifier("zone.undoEdit")
                }
            }
            if let steps = work.zoneSteps {
                previewBox(title: L.text("分区预览", "Zone preview"), note: work.zoneNotice, id: "zone.notice") {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                        stepLine(AppZonePlanner.stepLine(step, en: L.en), "zone.step.\(i)")
                    }
                    HStack(spacing: 8) {
                        Button(L.text("应用到这些窗口", "Place these windows")) { _ = work.confirmZones() }
                            .disabled(!steps.contains(where: \.isMove))
                            .accessibilityIdentifier("zone.confirm")
                        Button(L.text("取消", "Cancel")) { work.cancelZones() }
                            .accessibilityIdentifier("zone.cancel")
                    }
                }
            } else if !work.zoneNotice.isEmpty {
                Text(work.zoneNotice).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("zone.notice")
            }
            ForEach(work.stacks) { stack in
                if work.railShownID == stack.id {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.text("\(stack.zoneName) · 左侧图标", "\(stack.zoneName) · icons")).font(DS.sub()).foregroundColor(DS.text.secondary)
                        ZoneRailView(stack: stack) { id in _ = work.selectTab(id, in: stack.id) }
                    }
                } else {
                    Text(L.text("\(stack.zoneName)：移到左缘会滑出图标", "\(stack.zoneName): move to the left edge to show the icons"))
                        .font(DS.sub()).foregroundColor(DS.text.secondary)
                        .accessibilityIdentifier("zone.rail.armed.\(stack.id)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("zone.section")
    }

    @ViewBuilder
    private func roleRows(_ row: WorkController.AppRow, names: [String], rows: [[Int]], weights: [CGFloat]?) -> some View {
        let extra = ZoneWindowRoles.extras(work.windows, appKey: row.key)
        if !extra.isEmpty, let weights {
            ForEach(extra) { item in
                Button { work.pickedApp = row.key } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.label(en: L.en)).font(DS.body()).foregroundColor(.primary).lineLimit(1)
                            Text(L.text("这一扇单独指定", "Assign this window")).font(DS.sub()).foregroundColor(DS.text.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("zone.win.\(item.id)")
                .accessibilityLabel(L.text("\(row.name) 的\(item.label(en: false))", "\(row.name) \(item.label(en: true))"))
                ForEach(names.indices, id: \.self) { i in
                    Button(names[i]) {
                        guard let address = AppZonePlanner.address(index: i, columns: weights.count, rows: rows) else { return }
                        _ = work.assign(appKey: row.key, name: row.name, display: display, column: address.column, half: address.half, role: item.role)
                    }
                    .accessibilityIdentifier("zone.win.\(item.id).pick.\(i)")
                    .accessibilityLabel(names[i])
                }
            }
        }
    }

    private func zoneSubtitle(_ row: WorkController.AppRow, _ zone: AppZone?, names: [String]) -> String {
        let whereText: String
        if let zone, let weights = work.prefsProvider().weights(display.uuid),
           let index = zoneIndex(zone, columns: weights.count, rows: work.prefsProvider().rowPercents(display.uuid)),
           names.indices.contains(index) {
            whereText = names[index]
        } else if zone != nil {
            whereText = L.text("指定已失效", "Assignment no longer matches this layout")
        } else {
            whereText = L.text("未指定", "Not assigned")
        }
        let run = row.running ? L.text("正在运行", "Running") : L.text("未打开，不会启动", "Not open, will not launch")
        return whereText + " · " + run
    }

    private func zoneIndex(_ zone: AppZone, columns: Int, rows: [[Int]]) -> Int? {
        var cursor = 0
        for c in 0..<columns {
            let split = rows.indices.contains(c) && rows[c].count == 2
            if c == zone.column {
                if split {
                    if zone.half == .whole { return nil }
                    return zone.half == .bottom ? cursor + 1 : cursor
                }
                return zone.half == .whole ? cursor : nil
            }
            cursor += split ? 2 : 1
        }
        return nil
    }

    private func previewBox<C: View>(title: String, note: String, id: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(DS.body(.semibold))
            Text(note).font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func stepLine(_ text: String, _ id: String) -> some View {
        // 收成一个辅助功能元素：标识和朗读都在同一节点上。
        // 只给 Text 加 identifier 时，读到的往往是外层空标签，预览里的跳过原因就读不出来。
        Text(text).font(DS.sub()).foregroundColor(.primary).fixedSize(horizontal: false, vertical: true)
            .accessibilityElement()
            .accessibilityLabel(text)
            .accessibilityIdentifier(id)
    }

    private static func stepText(_ step: WorkStep) -> String {
        switch step {
        case .move(_, let app, let title, let display, _):
            let name = title.isEmpty ? app : "\(app) · \(title)"
            return L.text("将把「\(name)」移回「\(display)」上保存的位置。", "\(name) will move back to its saved place on “\(display)”.")
        case .skip(let reason):
            return reason.text(en: L.en)
        }
    }
}

/// 截图用的固定样例：预览里同时有将要移动和跳过的项，分区样例是左/中浏览器、右侧上下。不读取本机窗口。
struct WorkFeatureGallery: View {
    var english: Bool
    var body: some View {
        let move = WorkStep.move(windowID: 1, app: "Chrome", title: "Docs", display: english ? "Built-in" : "内建显示器", rect: .zero)
        let skipApp = WorkSkip.appNotRunning(app: "微信", title: "")
        let skipFit = WorkSkip.frameDoesNotFit(app: "Safari", title: "Inbox", display: english ? "Built-in" : "内建显示器", saved: "1728×1079", now: "1440×875")
        VStack(alignment: .leading, spacing: 12) {
            Text(english ? "Work Mode" : "工作模式").font(DS.title())
            Text(english
                 ? "Save selected windows. Restore shows a preview first. Nothing is launched or quit."
                 : "保存选中的窗口。恢复前先预览。不会启动应用，也不会退出任何应用。")
                .font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                .contrastTarget("work218.intro")
            VStack(alignment: .leading, spacing: 6) {
                Text(english ? "Restore preview · Writing" : "恢复预览 · 写作").font(DS.body(.semibold)).contrastTarget("work218.preview")
                Text(english ? "2 windows will move, 2 items will be skipped. Nothing moves until you confirm."
                     : "将移动 2 个窗口，跳过 2 项。确认后才会移动。")
                    .font(DS.sub()).foregroundColor(DS.text.secondary).contrastTarget("work218.summary")
                Text(Self.step(move, english: english)).font(DS.sub()).contrastTarget("work218.move")
                Text(skipApp.text(en: english)).font(DS.sub()).contrastTarget("work218.skipApp")
                Text(skipFit.text(en: english)).font(DS.sub()).contrastTarget("work218.skipFit")
                Text(english ? "Restore these windows" : "恢复这些窗口").font(DS.body(.medium)).contrastTarget("work218.confirm")
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).card()
            Text(english ? "Default app zones" : "应用默认分区").font(DS.title())
            Text(english ? "Chrome · Middle 1/2 · Running" : "Chrome · 中间 1/2 · 正在运行").font(DS.body()).contrastTarget("work218.zoneMid")
            Text(english ? "WeChat · Right 1/4 upper · Running" : "微信 · 右侧 1/4 上方 · 正在运行").font(DS.body()).contrastTarget("work218.zoneTop")
            Text(english ? "Notes · Right 1/4 lower · Not open, will not launch" : "备忘录 · 右侧 1/4 下方 · 未打开，不会启动").font(DS.body()).contrastTarget("work218.zoneBot")
            Text(english ? "Three or more windows can share one zone. A tab bar at the bottom of the zone switches among them." : "三扇及以上的窗口可以叠在同一个区。区底部的标签用来切换。")
                .font(DS.sub()).foregroundColor(DS.text.secondary).fixedSize(horizontal: false, vertical: true)
                .contrastTarget("work218.zoneNote")
            ZoneTabBarView(stack: ZoneStack(displayUUID: "M", zoneIndex: 2, zoneName: english ? "Right 1/4 upper" : "右侧 1/4 上方",
                                             rect: CGRect(x: 0, y: 0, width: 360, height: 400),
                                             tabs: [
                                                ZoneTab(windowID: 1, appKey: "com.tencent.xinWeChat", app: english ? "WeChat" : "微信", title: english ? "File Transfer" : "文件传输助手", role: .front),
                                                ZoneTab(windowID: 2, appKey: "ru.keepcoder.Telegram", app: "Telegram", title: "Work", role: .front),
                                                ZoneTab(windowID: 3, appKey: "com.tencent.qq", app: "QQ", title: english ? "Messages" : "消息", role: .front),
                                             ], selectedID: 1)) { _ in }
                .contrastTarget("work218.tabs")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private static func step(_ step: WorkStep, english: Bool) -> String {
        switch step {
        case .move(_, let app, let title, let display, _):
            return english ? "\(app) · \(title) will move back to its saved place on “\(display)”."
                : "将把「\(app) · \(title)」移回「\(display)」上保存的位置。"
        case .skip(let reason):
            return reason.text(en: english)
        }
    }
}
