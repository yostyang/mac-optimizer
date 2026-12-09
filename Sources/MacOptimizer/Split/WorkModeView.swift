// 2.18 工作模式与应用默认分区的界面。放在桌面分区页里，摘要以下可滚动。
// 恢复和应用都先出预览；确认前不移动窗口。不启动应用，不退出应用。
import SwiftUI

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
