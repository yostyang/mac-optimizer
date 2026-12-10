// 2.19.1：两个及以上的窗口已经落在同一个分区格子里时，切换条自己准备好。
// 2.19.2：这条换成左侧竖排图标，平时藏着。
// 格子用这块屏幕当前的布局（带鱼屏默认 1:2:1，即 25/50/25；自定义比例和上下拆分走同一份 zones）。
// 只认「窗口和格子大部分重合」。轻轻叠在格子边上、或两扇窗口彼此稍有重叠但没有占住同一个格子，都不算。
// 只读窗口列表。不移动、不启动、不退出。没有定时轮询：辅助功能通知、应用切换和鼠标松开合并成一次读取。
import AppKit
import ApplicationServices

struct ZoneTile: Equatable {
    var displayUUID: String
    var index: Int
    var name: String
    var rect: CGRect   // AX
}

enum ZoneTiles {
    /// 每块已启用分区的屏幕一份格子。没有布局的屏幕不产生格子，避免把随便重叠的窗口当成叠放。
    static func current(displays: [SplitDisplay], prefs: SplitPrefs, primaryHeight: CGFloat) -> [ZoneTile] {
        var out: [ZoneTile] = []
        for display in displays {
            guard let weights = prefs.weights(display.uuid),
                  let zones = prefs.zones(display.uuid, in: display.visible) else { continue }
            let names = SplitNames.names(columns: SplitNames.columns(weights: weights), rows: prefs.rowPercents(display.uuid))
            guard names.count == zones.count else { continue }
            for index in zones.indices {
                out.append(ZoneTile(displayUUID: display.uuid, index: index, name: names[index],
                                    rect: SplitLayout.toAX(zones[index], primaryHeight: primaryHeight)))
            }
        }
        return out
    }
}

enum ZoneTabCopy {
    static func auto(en: Bool) -> String {
        en
            ? "When two or more windows already share a zone, a vertical icon rail arms on the left edge and stays hidden until the pointer reaches that edge. You do not have to assign a default zone or choose Place these windows."
            : "两个或更多窗口已经在同一个区里时，左侧会准备一条竖排图标。平时藏着，指针移到这个区的左缘才滑出来。不必先指定「应用默认分区」，也不必点「应用到这些窗口」。"
    }
}

enum ZoneOccupancy {
    /// 窗口面积和格子面积都要有这么大的比例落在交集里。低于这个比例只算擦到边上。
    static let minimumCover: CGFloat = 0.75

    static func tile(for frame: CGRect, displayUUID: String, in tiles: [ZoneTile]) -> ZoneTile? {
        guard frame.width > 40, frame.height > 40 else { return nil }
        let windowArea = frame.width * frame.height
        guard windowArea > 1 else { return nil }
        var best: (ZoneTile, CGFloat)?
        for tile in tiles where tile.displayUUID == displayUUID {
            let inter = frame.intersection(tile.rect)
            guard !inter.isNull, inter.width > 0, inter.height > 0 else { continue }
            let tileArea = tile.rect.width * tile.rect.height
            guard tileArea > 1 else { continue }
            let shared = inter.width * inter.height
            let coverWindow = shared / windowArea
            let coverTile = shared / tileArea
            guard coverWindow >= minimumCover, coverTile >= minimumCover else { continue }
            let score = min(coverWindow, coverTile)
            if best == nil || score > best!.1 { best = (tile, score) }
        }
        return best?.0
    }

    /// 窗口中心落在哪块屏幕，就只用那块屏幕的格子。列表顺序是从前到后，第一扇当作当前最前面的。
    static func stacks(windows: [LiveWindow], displays: [SplitDisplay], tiles: [ZoneTile], primaryHeight: CGFloat) -> [ZoneStack] {
        struct Group { var tile: ZoneTile; var windows: [LiveWindow] }
        var groups: [String: Group] = [:]
        var order: [String] = []
        var seen = Set<UInt32>()
        for window in windows where seen.insert(window.id).inserted {
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            guard let display = displays.first(where: { SplitLayout.toAX($0.visible, primaryHeight: primaryHeight).contains(center) }),
                  let tile = tile(for: window.frame, displayUUID: display.uuid, in: tiles) else { continue }
            let key = tile.displayUUID + "#" + String(tile.index)
            if var group = groups[key] {
                group.windows.append(window)
                groups[key] = group
            } else {
                order.append(key)
                groups[key] = Group(tile: tile, windows: [window])
            }
        }
        var out: [ZoneStack] = []
        for key in order {
            guard let group = groups[key], group.windows.count >= 2 else { continue }
            let tabs = group.windows.map { window in
                ZoneTab(windowID: window.id, appKey: window.appKey, app: window.appName, title: window.title,
                        role: window.title.isEmpty ? .front : .title(window.title))
            }
            guard let selected = tabs.first?.windowID else { continue }
            out.append(ZoneStack(displayUUID: group.tile.displayUUID, zoneIndex: group.tile.index, zoneName: group.tile.name,
                                  rect: group.tile.rect, tabs: tabs, selectedID: selected))
        }
        return out
    }
}

/// 窗口变化时合并成一次列表读取。拖动过程中会连续收到通知，安静下来再读，不做周期轮询。
@MainActor
final class ZoneTabWatch {
    static let shared = ZoneTabWatch()
    static let quiet: TimeInterval = 0.45

    private(set) var started = false
    private(set) var pointerTapActive = false
    private var pending: DispatchWorkItem?
    private var observers: [pid_t: AXObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private var screenToken: NSObjectProtocol?
    private var mouseMonitor: Any?
    private var moveMonitor: Any?
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var lastPointer: CGPoint?
    private let notes: [CFString] = [
        kAXWindowCreatedNotification as CFString,
        kAXWindowMovedNotification as CFString,
        kAXWindowResizedNotification as CFString,
        kAXFocusedWindowChangedNotification as CFString,
    ]

    func start() {
        guard !started, !MOTests.active else { return }
        started = true
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in names {
            let relaunch = name == NSWorkspace.didLaunchApplicationNotification || name == NSWorkspace.didTerminateApplicationNotification
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    if relaunch { self?.resync() }
                    self?.schedule()
                }
            })
        }
        screenToken = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.schedule() }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { _ in
            onMainActor { ZoneTabWatch.shared.schedule() }
        }
        resync()
        noteMoved()
    }

    func stop() {
        pending?.cancel()
        pending = nil
        for pid in Array(observers.keys) { remove(pid) }
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { center.removeObserver(token) }
        workspaceTokens = []
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
        screenToken = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        teardownPointerTap()
        started = false
        ZoneTabOverlay.show([])
    }

    /// 2.19.5：只在存在叠放区时开启全局鼠标监听，无叠放区时彻底休眠以保持零额外 CPU 开销。
    func setPointerTracking(enabled: Bool) {
        guard started, !MOTests.active else { return }
        if enabled == pointerTapActive { return }
        pointerTapActive = enabled
        if enabled {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            } else if moveMonitor == nil {
                installPointerTap()
            }
        } else {
            lastPointer = nil
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: false)
            }
            if let moveMonitor {
                NSEvent.removeMonitor(moveMonitor)
                self.moveMonitor = nil
            }
        }
    }

    private func teardownPointerTap() {
        pointerTapActive = false
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        eventTap = nil
        tapSource = nil
        lastPointer = nil
    }

    /// 全局鼠标移动监听收不到连续的 mouseMoved。用只听不拦的事件钩，第一次划过左缘就能判中。
    private func installPointerTap() {
        let mask = (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: CGEventMask(mask), callback: zoneRailEventTap, userInfo: nil) else {
            moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
                let screen = NSEvent.mouseLocation
                let height = SplitController.shared.screens.primaryHeight
                ZoneTabWatch.shared.notePointer(at: CGPoint(x: screen.x, y: height - screen.y))
            }
            return
        }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: pointerTapActive)
    }

    func reenableTap() {
        if pointerTapActive, let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
    }

    /// 指针移动只做热区判断，不重新读窗口列表。坐标与窗口列表相同（主屏左上、y 向下）。
    func notePointer(at point: CGPoint) {
        guard started, pointerTapActive, !MOTests.active else { return }
        let previous = lastPointer
        lastPointer = point
        WorkController.shared.notePointer(point, from: previous)
    }

    /// 布局或本程序自己移动了窗口：已经在跑就立刻对一下，测试里不碰真实窗口。
    func noteMoved() {
        guard started, !MOTests.active else { return }
        WorkController.shared.refreshObservedTabs()
    }

    func schedule() {
        guard started else { return }
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.resync()
            WorkController.shared.refreshObservedTabs()
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quiet, execute: item)
    }

    private func resync() {
        guard AXIsProcessTrusted() else {
            for pid in Array(observers.keys) { remove(pid) }
            return
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier > 0 && $0.processIdentifier != getpid()
        }
        let live = Set(apps.map(\.processIdentifier))
        for pid in observers.keys where !live.contains(pid) { remove(pid) }
        for app in apps where observers[app.processIdentifier] == nil { watch(app.processIdentifier) }
    }

    private func watch(_ pid: pid_t) {
        var observer: AXObserver?
        guard AXObserverCreate(pid, zoneTabAXCallback, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        var added = false
        for note in notes where AXObserverAddNotification(observer, app, note, nil) == .success { added = true }
        guard added else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func remove(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        let app = AXUIElementCreateApplication(pid)
        for note in notes { _ = AXObserverRemoveNotification(observer, app, note) }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }
}

private func zoneTabAXCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    onMainActor { ZoneTabWatch.shared.schedule() }
}

private func zoneRailEventTap(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if Thread.isMainThread {
            MainActor.assumeIsolated { ZoneTabWatch.shared.reenableTap() }
        } else {
            onMainActor { ZoneTabWatch.shared.reenableTap() }
        }
        return Unmanaged.passUnretained(event)
    }
    let point = event.location
    if Thread.isMainThread {
        MainActor.assumeIsolated { ZoneTabWatch.shared.notePointer(at: point) }
    } else {
        onMainActor { ZoneTabWatch.shared.notePointer(at: point) }
    }
    return Unmanaged.passUnretained(event)
}
