// 2.18–2.21：工作模式与应用默认分区的状态控制（从 WorkModeView.swift 拆出）。
import AppKit
import SwiftUI

@MainActor
final class WorkController: ObservableObject {
    static let shared = WorkController(listing: SystemWorkWindows.shared, mover: SystemWorkWindows.shared, defaults: .standard)

    @Published var draftName = ""
    @Published var selected: Set<UInt32> = []
    @Published var windows: [LiveWindow] = []
    @Published var showSuggestions = false
    @Published var pickedApp: String?
    @Published var restorePlan: WorkPlan?
    @Published var zoneSteps: [AppZonePlanner.Step]?
    @Published var stacks: [ZoneStack] = []
    @Published var railShownID: String?
    @Published var notice = ""
    @Published var zoneNotice = ""
    @Published var undoMoveLabel = ""
    @Published var undoLayoutLabel = ""
    @Published var undoZoneEditLabel = ""
    @Published private(set) var revision = 0

    private var listing: WorkWindowListing
    private var mover: WorkWindowMoving
    private var defaults: UserDefaults
    private(set) var store: WorkStore
    private(set) var zoneStore: AppZoneStore
    var screensProvider: () -> SplitScreens = { SplitController.shared.screens }
    var prefsProvider: () -> SplitPrefs = { SplitController.shared.prefs }
    private var screens: SplitScreens { screensProvider() }
    private var prefs: SplitPrefs { prefsProvider() }
    private var stagedLayoutID: UUID?
    private var stagedZoneDisplay: String?
    private var cachedTiles: [ZoneTile] = []
    private var hasCachedTiles = false
    private var cachedDockHidesOnLeft: Bool?
    /// 2.19.5：自检用计数，验证无叠放区或缓存命中时不会重复扫描屏幕与偏好。
    private(set) var pointerEvalCount = 0

    init(listing: WorkWindowListing, mover: WorkWindowMoving, defaults: UserDefaults) {
        self.listing = listing
        self.mover = mover
        self.defaults = defaults
        store = WorkStore(defaults)
        zoneStore = AppZoneStore(defaults)
    }

    /// 界面测试换上假窗口和独立设置，结束时恢复。不会去移动真实窗口。
    func beginTest(listing: WorkWindowListing, mover: WorkWindowMoving, defaults: UserDefaults) -> () -> Void {
        let previous = (self.listing, self.mover, self.defaults, screensProvider, prefsProvider)
        let flags = (draftName, selected, showSuggestions, pickedApp, stagedLayoutID, stagedZoneDisplay, undoMoveLabel, undoLayoutLabel, undoZoneEditLabel, notice, zoneNotice, layoutUndo, zoneUndo, moveUndo)
        self.listing = listing
        self.mover = mover
        self.defaults = defaults
        store = WorkStore(defaults)
        zoneStore = AppZoneStore(defaults)
        cachedTiles = []
        hasCachedTiles = false
        cachedDockHidesOnLeft = nil
        pointerEvalCount = 0
        clearTransient()
        refresh()
        return { [weak self] in
            guard let self else { return }
            self.listing = previous.0
            self.mover = previous.1
            self.defaults = previous.2
            self.screensProvider = previous.3
            self.prefsProvider = previous.4
            self.store = WorkStore(previous.2)
            self.zoneStore = AppZoneStore(previous.2)
            self.cachedTiles = []
            self.hasCachedTiles = false
            self.cachedDockHidesOnLeft = nil
            self.pointerEvalCount = 0
            self.draftName = flags.0
            self.selected = flags.1
            self.showSuggestions = flags.2
            self.pickedApp = flags.3
            self.stagedLayoutID = flags.4
            self.stagedZoneDisplay = flags.5
            self.undoMoveLabel = flags.6
            self.undoLayoutLabel = flags.7
            self.undoZoneEditLabel = flags.8
            self.notice = flags.9
            self.zoneNotice = flags.10
            self.layoutUndo = flags.11
            self.zoneUndo = flags.12
            self.moveUndo = flags.13
            self.restorePlan = nil
            self.zoneSteps = nil
            self.stacks = []
            self.rail = ZoneRailClock()
            self.railShownID = nil
            self.railTimer?.cancel()
            self.refresh()
        }
    }

    func refresh() { _ = refreshObservedTabs() }

    /// 按窗口现在的位置决定哪些区准备左侧图标。预览还没确认时不改页里的预览，也不为此把浮层抬起来。
    /// 图标顺序保持第一次看见的先后。高亮跟着当前最前面的窗口。不移动窗口，不启动应用，不退出应用。
    @discardableResult
    func refreshObservedTabs() -> [ZoneStack] {
        windows = listing.liveWindows()
        if stagedZoneDisplay != nil {
            revision += 1
            return stacks
        }
        let tiles = ZoneTiles.current(displays: screens.displays, prefs: prefs, primaryHeight: screens.primaryHeight)
        cachedTiles = tiles
        hasCachedTiles = true
        cachedDockHidesOnLeft = DockAutoHide.hidesOnLeft
        let built = ZoneOccupancy.stacks(windows: windows, displays: screens.displays, tiles: tiles, primaryHeight: screens.primaryHeight)
        let merged = built.map { fresh -> ZoneStack in
            var copy = fresh
            let previous = stacks.first { $0.id == fresh.id }?.tabs ?? []
            copy.tabs = ZoneRailOrder.merge(previous: previous, fresh: fresh.tabs)
            copy.selectedID = fresh.selectedID
            return copy
        }
        if let shown = rail.shownID, !merged.contains(where: { $0.id == shown }) {
            rail.shownID = nil
            railShownID = nil
        }
        stacks = merged
        ZoneTabWatch.shared.setPointerTracking(enabled: !merged.isEmpty)
        ZoneTabOverlay.show(stacks, revealed: rail.shownID)
        revision += 1
        return stacks
    }

    /// 指针到了某个已准备好的区的左缘，图标条才滑出来。离开热区和图标条之后稍等再藏起来。
    /// 测试传入时间，避免真的等。不移动窗口。
    func notePointer(_ point: CGPoint, from previous: CGPoint? = nil, now: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        guard stagedZoneDisplay == nil, (!stacks.isEmpty || rail.shownID != nil) else { return }
        pointerEvalCount += 1
        let tiles = hasCachedTiles ? cachedTiles : ZoneTiles.current(displays: screens.displays, prefs: prefs, primaryHeight: screens.primaryHeight)
        let dockLeft = DockAutoHide.leftOverride ?? cachedDockHidesOnLeft ?? DockAutoHide.hidesOnLeft
        let hit = ZoneRailHover.hit(point, from: previous, stacks: stacks, tiles: tiles, dockAutoHidesOnLeft: dockLeft, shownID: rail.shownID)
        let wasShown = rail.shownID
        let wasDue = rail.nextTime
        rail.pointer(hit: hit, at: now)
        if rail.shownID == wasShown && rail.nextTime == wasDue { return }
        railShownID = rail.shownID
        scheduleRail(now: now)
        ZoneTabOverlay.show(stacks, revealed: rail.shownID)
        revision += 1
    }

    private var rail = ZoneRailClock()
    private var railTimer: DispatchWorkItem?

    private func scheduleRail(now: TimeInterval) {
        railTimer?.cancel()
        guard !MOTests.active, let when = rail.nextTime else { return }
        let delay = max(0, when - now)
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let t = Date().timeIntervalSinceReferenceDate
            self.rail.flush(t)
            self.railShownID = self.rail.shownID
            ZoneTabOverlay.show(self.stacks, revealed: self.rail.shownID)
            self.revision += 1
            self.scheduleRail(now: t)
        }
        railTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func toggle(_ id: UInt32) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        selected = selected
    }

    @discardableResult
    func saveSelected(now: Date = Date(), id: UUID = UUID()) -> String {
        switch WorkPlanner.capture(name: draftName, selected: selected, live: listing.liveWindows(), displays: screens.displays, primaryHeight: screens.primaryHeight, now: now, id: id, existingNames: store.layouts().map(\.name)) {
        case .failure(let error):
            notice = error.text(en: L.en)
        case .success(let layout):
            let previous = store.layouts()
            var all = previous
            all.insert(layout, at: 0)
            guard store.write(all) else {
                notice = L.text("没能写入设置，工作模式没有保存。", "The layout could not be saved.")
                revision += 1
                return notice
            }
            rememberLayouts(previous, label: L.text("撤销保存「\(layout.name)」", "Undo saving “\(layout.name)”"))
            selected = []
            draftName = ""
            notice = L.text("已保存工作模式「\(layout.name)」，共 \(layout.windows.count) 个窗口。可以撤销这次保存。", "Saved work mode “\(layout.name)” with \(layout.windows.count) windows. You can undo this save.")
        }
        revision += 1
        return notice
    }

    @discardableResult
    func deleteLayout(_ id: UUID) -> String {
        let previous = store.layouts()
        guard let layout = previous.first(where: { $0.id == id }) else {
            notice = L.text("这个工作模式已经不在了。", "That work mode is already gone.")
            return notice
        }
        guard store.write(previous.filter { $0.id != id }) else {
            notice = L.text("没能写入设置，没有删除。", "Could not update settings. Nothing was deleted.")
            return notice
        }
        if stagedLayoutID == id { stagedLayoutID = nil; restorePlan = nil }
        rememberLayouts(previous, label: L.text("撤销删除「\(layout.name)」", "Undo deleting “\(layout.name)”"))
        notice = L.text("已删除「\(layout.name)」。可以撤销这次删除，窗口没有移动。", "Deleted “\(layout.name)”. You can undo this delete. No window was moved.")
        revision += 1
        return notice
    }

    @discardableResult
    func rename(_ id: UUID, to name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { notice = WorkSaveError.emptyName.text(en: L.en); return notice }
        if trimmed.count > 40 { notice = WorkSaveError.nameTooLong.text(en: L.en); return notice }
        let previous = store.layouts()
        guard let idx = previous.firstIndex(where: { $0.id == id }) else {
            notice = L.text("这个工作模式已经不在了。", "That work mode is already gone.")
            return notice
        }
        if previous.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            notice = WorkSaveError.duplicateName(trimmed).text(en: L.en)
            return notice
        }
        var all = previous
        all[idx].name = trimmed
        guard store.write(all) else {
            notice = L.text("没能写入设置，没有改名。", "Could not update settings. The name was not changed.")
            return notice
        }
        rememberLayouts(previous, label: L.text("撤销重命名", "Undo rename"))
        notice = L.text("已把工作模式改名为「\(trimmed)」。可以撤销。", "Renamed the work mode to “\(trimmed)”. You can undo.")
        revision += 1
        return notice
    }

    @discardableResult
    func undoLayoutEdit() -> String {
        guard let previous = layoutUndo else {
            notice = L.text("没有可撤销的工作模式改动。", "There is no work-mode edit to undo.")
            return notice
        }
        guard store.write(previous) else {
            notice = L.text("没能写回设置，撤销没有完成。", "Could not write settings back. The undo did not finish.")
            return notice
        }
        layoutUndo = nil
        undoLayoutLabel = ""
        notice = L.text("已撤销上一次对工作模式列表的修改，窗口位置没有变。", "Undid the last change to the work-mode list. Window positions were not changed.")
        revision += 1
        return notice
    }

    @discardableResult
    func stageRestore(_ id: UUID) -> String {
        guard let layout = store.layout(id) else {
            stagedLayoutID = nil
            restorePlan = nil
            notice = L.text("这个工作模式已经不在了，没有移动窗口。", "That work mode is gone. No window was moved.")
            revision += 1
            return notice
        }
        let plan = WorkPlanner.plan(layout: layout, displays: screens.displays, primaryHeight: screens.primaryHeight, live: listing.liveWindows())
        stagedLayoutID = id
        restorePlan = plan
        notice = plan.summary(en: L.en) + (L.en ? " Confirming checks the windows again." : "确认时会再核对一次。")
        revision += 1
        return notice
    }

    func cancelRestore() {
        stagedLayoutID = nil
        restorePlan = nil
        notice = L.text("已取消预览，窗口没有移动。", "Preview cancelled. No window was moved.")
        revision += 1
    }

    @discardableResult
    func confirmRestore() -> String {
        guard let id = stagedLayoutID else {
            notice = L.text("先预览再恢复。还没有预览，窗口没有移动。", "Preview the layout first. Nothing was moved.")
            return notice
        }
        guard let layout = store.layout(id) else {
            stagedLayoutID = nil
            restorePlan = nil
            notice = L.text("这个工作模式已经不在了，没有移动窗口。", "That work mode is gone. No window was moved.")
            revision += 1
            return notice
        }
        let plan = WorkPlanner.plan(layout: layout, displays: screens.displays, primaryHeight: screens.primaryHeight, live: listing.liveWindows())
        stagedLayoutID = nil
        restorePlan = plan
        let outcome = WorkApply.apply(plan: plan, mover: mover)
        if !outcome.undo.isEmpty {
            moveUndo = outcome.undo
            undoMoveLabel = L.text("撤销这次恢复", "Undo this restore")
        }
        notice = outcome.summary(en: L.en)
        _ = refreshObservedTabs()
        return notice
    }

    @discardableResult
    func undoMove() -> String {
        guard !moveUndo.isEmpty else {
            notice = L.text("没有可撤销的窗口移动。", "There is no window move to undo.")
            return notice
        }
        let items = moveUndo
        moveUndo = []
        undoMoveLabel = ""
        let result = WorkApply.undo(items, mover: mover)
        notice = WorkApply.undoSummary(restored: result.restored, skipped: result.skipped, en: L.en)
        zoneNotice = notice
        _ = refreshObservedTabs()
        return notice
    }

    @discardableResult
    func assign(appKey: String, name: String, display: SplitDisplay, column: Int, half: AppZoneHalf, role: WindowRole = .front) -> String {
        var all = zoneStore.all()
        let previous = all
        var zone = AppZone(appKey: appKey, appName: name, displayUUID: display.uuid, displayName: display.name, column: column, half: half, role: role)
        let others = all.filter { $0.id != zone.id && $0.displayUUID == zone.displayUUID && $0.column == zone.column && $0.half == zone.half }
        if !others.isEmpty {
            zone.joinsStack = true
            for index in all.indices where all[index].displayUUID == zone.displayUUID && all[index].column == zone.column && all[index].half == zone.half {
                all[index].joinsStack = true
            }
        }
        if let i = all.firstIndex(where: { $0.id == zone.id }) { all[i] = zone } else { all.append(zone) }
        guard zoneStore.write(all) else {
            zoneNotice = L.text("没能写入设置，分区指定没有保存。", "Could not save the zone assignment.")
            return zoneNotice
        }
        rememberZones(previous, label: L.text("撤销「\(name)」的分区指定", "Undo \(name)'s zone assignment"))
        if zone.joinsStack {
            zoneNotice = L.text("已把「\(name)」叠进这个区。还没有移动窗口。确认应用后，移到这个区的左缘，图标条会滑出来。", "Stacked \(name) into this zone. No window has moved. After you apply, move to the left edge of the zone and the icon rail slides out.")
        } else if role != .front {
            zoneNotice = L.text("已把「\(name)」的\(role.text(en: false))指定到这个区。还没有移动窗口，可以撤销这次指定。", "Assigned \(role.text(en: true)) of \(name) to this zone. No window has moved. You can undo this assignment.")
        } else {
            zoneNotice = L.text("已把「\(name)」指定到这个区。还没有移动窗口，可以撤销这次指定。", "Assigned \(name) to this zone. No window has moved. You can undo this assignment.")
        }
        revision += 1
        return zoneNotice
    }

    @discardableResult
    func clearAssignment(appKey: String, displayUUID: String) -> String {
        let previous = zoneStore.all()
        guard previous.contains(where: { $0.appKey == appKey && $0.displayUUID == displayUUID }) else {
            zoneNotice = L.text("这项还没有指定分区。", "This app has no zone assignment.")
            return zoneNotice
        }
        guard zoneStore.write(previous.filter { !($0.appKey == appKey && $0.displayUUID == displayUUID) }) else {
            zoneNotice = L.text("没能写入设置，没有取消指定。", "Could not update settings. The assignment was not cleared.")
            return zoneNotice
        }
        rememberZones(previous, label: L.text("撤销取消分区指定", "Undo clearing the zone assignment"))
        zoneNotice = L.text("已取消分区指定。窗口没有移动，可以撤销。", "Cleared the zone assignment. No window was moved. You can undo.")
        revision += 1
        return zoneNotice
    }

    @discardableResult
    func undoZoneEdit() -> String {
        guard let previous = zoneUndo else {
            zoneNotice = L.text("没有可撤销的分区指定。", "There is no zone assignment to undo.")
            return zoneNotice
        }
        guard zoneStore.write(previous) else {
            zoneNotice = L.text("没能写回设置，撤销没有完成。", "Could not write settings back. The undo did not finish.")
            return zoneNotice
        }
        zoneUndo = nil
        undoZoneEditLabel = ""
        zoneNotice = L.text("已撤销上一次分区指定，窗口位置没有变。", "Undid the last zone assignment. Window positions were not changed.")
        revision += 1
        return zoneNotice
    }

    @discardableResult
    func stageZones(displayUUID: String) -> String {
        guard let display = screens.displays.first(where: { $0.uuid == displayUUID }) else {
            zoneNotice = L.text("这块屏幕不在了，没有移动窗口。", "That display is gone. No window was moved.")
            return zoneNotice
        }
        let steps = AppZonePlanner.plan(assignments: zoneStore.all(), display: display, prefs: prefs, primaryHeight: screens.primaryHeight, live: listing.liveWindows())
        guard !steps.isEmpty else {
            stagedZoneDisplay = nil
            zoneSteps = nil
            zoneNotice = L.text("这块屏幕还没有应用默认分区。没有移动窗口。", "This display has no default app zones. No window was moved.")
            revision += 1
            return zoneNotice
        }
        stagedZoneDisplay = displayUUID
        zoneSteps = steps
        syncStacks(from: steps)
        zoneNotice = AppZonePlanner.summary(steps, en: L.en)
        revision += 1
        return zoneNotice
    }

    func cancelZones() {
        stagedZoneDisplay = nil
        zoneSteps = nil
        zoneNotice = L.text("已取消预览，窗口没有移动。", "Preview cancelled. No window was moved.")
        _ = refreshObservedTabs()
    }

    @discardableResult
    func confirmZones() -> String {
        guard let uuid = stagedZoneDisplay, let display = screens.displays.first(where: { $0.uuid == uuid }) else {
            zoneNotice = L.text("先预览再应用。还没有预览，窗口没有移动。", "Preview the zones first. Nothing was moved.")
            return zoneNotice
        }
        let steps = AppZonePlanner.plan(assignments: zoneStore.all(), display: display, prefs: prefs, primaryHeight: screens.primaryHeight, live: listing.liveWindows())
        stagedZoneDisplay = nil
        zoneSteps = steps
        let outcome = AppZoneApply.apply(steps: steps, mover: mover)
        syncStacks(from: steps)
        if let raiser = mover as? ZoneWindowRaising {
            for stack in stacks { _ = raiser.raise(id: stack.selectedID) }
        }
        _ = refreshObservedTabs()
        if !outcome.undo.isEmpty {
            moveUndo = outcome.undo
            undoMoveLabel = L.text("撤销这次分区", "Undo this placement")
        }
        zoneNotice = outcome.lines.joined(separator: L.en ? " " : "")
        revision += 1
        return zoneNotice
    }

    /// 点左侧图标：激活这扇窗口所在的、已经在运行的应用，再把它提到前面。
    /// 不改别人的位置，不改图标顺序，不启动、不退出。
    @discardableResult
    func selectTab(_ windowID: UInt32, in stackID: String) -> String {
        guard let index = stacks.firstIndex(where: { $0.id == stackID }), let next = stacks[index].selecting(windowID), ZoneTabSwitch.windowToRaise(windowID, in: stacks[index]) != nil else {
            zoneNotice = L.text("这个标签已经不在了。没有移动窗口，也没有启动应用。", "That tab is gone. No window was moved, and no app was launched.")
            return zoneNotice
        }
        guard let raiser = mover as? ZoneWindowRaising else {
            zoneNotice = L.text("没能把这个窗口切到前面。位置没有改，也没有退出任何应用。", "Could not bring that window forward. Positions were not changed, and no app was quit.")
            return zoneNotice
        }
        let pid = windows.first { $0.id == windowID }?.pid ?? listing.liveWindows().first { $0.id == windowID }?.pid ?? 0
        let brought: Bool
        if let activator = mover as? ZoneAppActivating {
            brought = ZoneFrontSequence.bring(id: windowID, pid: pid, raise: { raiser.raise(id: $0) }, activate: { activator.activate(pid: $0) })
        } else {
            brought = ZoneFrontSequence.bring(id: windowID, pid: pid, raise: { raiser.raise(id: $0) }, activate: nil)
        }
        guard brought else {
            zoneNotice = L.text("没能把这个窗口切到前面。位置没有改，也没有退出任何应用。", "Could not bring that window forward. Positions were not changed, and no app was quit.")
            return zoneNotice
        }
        stacks[index] = next
        ZoneTabOverlay.show(stacks, revealed: rail.shownID)
        let tab = next.tabs.first { $0.windowID == windowID }
        let name = tab?.label(en: L.en) ?? ""
        zoneNotice = L.text("已切换到「\(name)」。窗口仍在这个区里。", "Switched to “\(name)”. The window stays in this zone.")
        revision += 1
        return zoneNotice
    }

    private func syncStacks(from steps: [AppZonePlanner.Step]) {
        let built = ZoneStackBuilder.stacks(from: steps, live: listing.liveWindows())
        stacks = built.map { fresh in
            guard let old = stacks.first(where: { $0.id == fresh.id }), fresh.tabs.contains(where: { $0.windowID == old.selectedID }) else { return fresh }
            var copy = fresh
            copy.selectedID = old.selectedID
            return copy
        }
    }

    func commandItems(_ q: String) -> [CmdItem] {
        var out: [CmdItem] = []
        for layout in store.layouts().prefix(8) {
            guard CmdIndex.matches(q, "工作模式 \(layout.name) work-layout") else { continue }
            let id = layout.id
            let name = layout.name
            out.append(CmdItem(id: "work.layout.\(id.uuidString)", kind: .action,
                               title: L.text("预览工作模式「\(name)」", "Preview work mode “\(name)”"),
                               subtitle: L.text("先预览，确认后才移动窗口", "Preview first. Windows move only after you confirm."),
                               symbol: "rectangle.3.group",
                               actions: [CmdAction(title: L.text("预览", "Preview"), hint: "↵", group: "工作模式", run: { [weak self] in
                                   guard let self else { return }
                                   _ = self.stageRestore(id)
                                   Nav.shared.sel = .split
                                   UIState.shared.openMain()
                               })]))
        }
        if !moveUndo.isEmpty, CmdIndex.matches(q, "撤销恢复工作模式 undo-work-layout") {
            out.append(CmdItem(id: "work.undo", kind: .action,
                               title: undoMoveLabel.isEmpty ? L.text("撤销上一次窗口移动", "Undo the last window move") : undoMoveLabel,
                               subtitle: L.text("把上一次恢复或分区移回原处", "Move the last restore or zone placement back."),
                               symbol: "arrow.uturn.backward",
                               actions: [CmdAction(title: L.text("撤销", "Undo"), hint: "↵", group: "工作模式", run: { [weak self] in
                                   guard let self else { return }
                                   SplitHUD.show(self.undoMove())
                               })]))
        }
        return out
    }

    private var layoutUndo: [WorkLayout]?
    private var zoneUndo: [AppZone]?
    private var moveUndo: [WorkUndoItem] = []

    private func rememberLayouts(_ previous: [WorkLayout], label: String) {
        layoutUndo = previous
        undoLayoutLabel = label
    }
    private func rememberZones(_ previous: [AppZone], label: String) {
        zoneUndo = previous
        undoZoneEditLabel = label
    }
    private func clearTransient() {
        draftName = ""
        selected = []
        showSuggestions = false
        pickedApp = nil
        restorePlan = nil
        zoneSteps = nil
        stacks = []
        rail = ZoneRailClock()
        railShownID = nil
        railTimer?.cancel()
        notice = ""
        zoneNotice = ""
        undoMoveLabel = ""
        undoLayoutLabel = ""
        undoZoneEditLabel = ""
        stagedLayoutID = nil
        stagedZoneDisplay = nil
        layoutUndo = nil
        zoneUndo = nil
        moveUndo = []
    }

    struct AppRow: Identifiable, Equatable {
        var key: String
        var name: String
        var running: Bool
        var id: String { key }
    }

    /// 当前屏幕上、界面要列出的应用：已指定的、正在运行的，展开后加上常用应用。
    func appRows(on display: SplitDisplay) -> [AppRow] {
        var out: [AppRow] = []
        var seen = Set<String>()
        func add(_ key: String, _ name: String) {
            guard !key.isEmpty, seen.insert(key).inserted else { return }
            out.append(AppRow(key: key, name: name, running: windows.contains { $0.appKey == key }))
        }
        for zone in zoneStore.forDisplay(display.uuid) { add(zone.appKey, zone.appName) }
        for w in windows { add(w.appKey, w.appName) }
        if showSuggestions { for s in AppZoneCatalog.suggestions { add(s.bundleID, s.name) } }
        return out
    }
}

