import SwiftUI
import AppKit

@MainActor
enum V234Tests {
    typealias T = MOTests
    static let t = Date(timeIntervalSince1970: 1_700_000_000)
    static let path = "/Applications/Browser.app"

    static func row(_ pid: Int32, _ mb: Double, start: Date? = nil, path: String = path) -> RawProcSample {
        let name = pid == 1001 ? "Browser" : "Worker \(pid)"
        let owner = ProcOwner(name: "Browser", bundlePath: path, kind: pid == 1001 ? .app : .helper)
        return RawProcSample(pid: pid, startTime: start ?? t.addingTimeInterval(-500), name: name,
                             path: path, owner: owner, cpu: Double(2000 - pid) / 100, memMB: mb)
    }

    static func fixture() -> Snapshot {
        let tracker = ProcGrowthTracker()
        let rows = (1001...1010).map { row(Int32($0), Double(1100 - $0)) }
        _ = tracker.record(samples: rows, at: t)
        var x = Snapshot()
        x.uptime = 1000
        x.cpu = 25; x.memTotalGB = 32; x.memUsedGB = 26; x.diskTotalGB = 512; x.diskFreeGB = 220
        x.memPressure = 2
        x.procSnap = tracker.record(samples: [row(1001, 200)] + rows.dropFirst(), at: t.addingTimeInterval(12))
        return x
    }

    static func tests() {
        T.sec("2.34 应用净变化与可见进程")
        let tracker = ProcGrowthTracker()
        let old = [row(1001, 100), row(1002, 500)]
        _ = tracker.record(samples: old, at: t)
        let warm = tracker.record(samples: old, at: t.addingTimeInterval(6))
        T.check(warm.processes.allSatisfy { !$0.isNewProcess && $0.memDeltaMB == nil }, "已运行 506 秒的进程在预热第 6 秒显示采集中")
        for sec in stride(from: 10, through: 50, by: 10) {
            _ = tracker.record(samples: old, at: t.addingTimeInterval(Double(sec)))
        }
        let fresh = [row(1001, 120), row(1003, 700, start: t.addingTimeInterval(59))]
        let end = tracker.record(samples: fresh, at: t.addingTimeInterval(60))
        let app = end.apps.first
        T.check(app?.memMB == 820 && app?.memDeltaMB == 220 && app?.membersChanged == true && app?.coverageSeconds == 60,
                "成员更替时 600 到 820 的应用净变化是 +220 MB")
        T.check(end.processes[0].memDeltaMB == 20 && end.processes[1].isNewProcess && end.processes[1].memDeltaMB == nil,
                "主进程只增长 20 MB，新进程没有伪造增量")
        let moved = tracker.record(samples: fresh, at: t.addingTimeInterval(71))
        T.check(moved.windowCoverage == 51 && moved.apps.first?.coverageSeconds == 51, "滑窗按实际端点计算 51 秒，不凑足 60 秒")
        let restart = tracker.record(samples: [row(1001, 900, start: t.addingTimeInterval(72))], at: t.addingTimeInterval(73))
        T.check(restart.apps.first?.memDeltaMB == nil, "同路径应用重启不继承旧样本")
        let gap = tracker.record(samples: fresh, at: t.addingTimeInterval(100))
        T.check(gap.apps.first?.memDeltaMB == nil && gap.windowCoverage == 0, "恢复采样时重建应用基线")
        var x = fixture()
        guard let group = MonitorVerdict.suggestion(x) else { T.check(false, "内存压力高时找到变化最大的应用"); return }
        T.check(group.id == x.procSnap.resourceApps(paths: [path]).first?.id && group.coverageSeconds == 12,
                "结论与资源排行定位到同一个应用，实际覆盖 12 秒")
        x.memPressure = 1
        T.check(MonitorVerdict.suggestion(x) == nil, "压力正常时不提示异常")
        let shown = group.visibleChildren(query: "", expanded: true, showAll: false)
        T.check(shown.count == 8 && shown.last?.id == 1008 && group.visibleChildren(query: "", expanded: true, showAll: true).count == 10,
                "默认只可选 8 项，查看其余后可选全部 10 项")
        for q in ["1010", "Worker 1010"] {
            let matches = ProcGrowthTracker.groupedApps(from: x.procSnap.apps, sort: .cpu, query: q, limit: 8)
            T.check(matches.first?.visibleChildren(query: q, expanded: false, showAll: false).map(\.id) == [1010],
                    "按 \(q) 定位第 10 项，无需先展开")
        }
        let many = (1...20).map { row(Int32($0), Double($0), path: "/App\($0).app") }
        let snap = ProcGrowthTracker().record(samples: many, at: t)
        let filtered = snap.resourceApps(paths: Set(many.prefix(18).map(\.path)))
        T.check(filtered.count == 15 && filtered.first?.memMB == 18 && filtered.last?.memMB == 4,
                "资源排行先筛普通应用，再取内存前 15 项")
    }

    static func navigation(_ window: NSWindow) {
        let root = window.contentView!
        let previous = Nav.shared.sel
        defer { Nav.shared.sel = previous; T.settle(0.3) }
        Nav.shared.sel = .tool(.resources)
        T.check(T.waitUntil(5) { T.find1(root, id: "resources.inspect") != nil }, "资源排行从实时采样取得普通应用")
        T.find1(root, id: "resources.inspect")?.press()
        T.check(T.waitUntil(3) { Nav.shared.sel == .monitor && T.find1(root, id: "monitor.showAllApps") != nil },
                "从资源排行查看进程明细，进入已定位的监控列表")
        T.find1(root, id: "monitor.showAllApps")?.press()
        T.check(T.waitUntil(2) { T.find1(root, id: "monitor.showAllApps") == nil }, "查看全部取消应用定位")
    }

    static func ui() {
        T.sec("2.34 从内存压力定位到子进程")
        let monitor = Monitor()
        monitor.inject(fixture(), cpu: [], gpu: [], up: [], down: [])
        let w = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 860, height: 700),
                         styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DashboardView(m: monitor))
        let previous = Shell.shared.listHandler
        w.contentView = host
        w.orderFrontRegardless()
        defer {
            w.orderOut(nil)
            w.contentView = NSView()
            T.settle(0.1)
            Shell.shared.listHandler = previous
        }
        T.settle(0.3)
        T.find1(host, id: "monitor.inspectGrowth")?.press()
        T.check(T.waitUntil(2) { T.find1(host, id: "monitor.showAllApps") != nil && T.find1(host, id: "proc.child.1001") != nil },
                "点击压力提示定位应用，自动展开进程")
        func send(_ code: UInt16) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code) { _ = Shell.shared.handle(e) }
        }
        for _ in 0..<10 { send(Key.down) }
        T.check(FooterContext.shared.current(.monitor)?.name == "Worker 1008", "键盘不能选到未显示的第 9 项")
        T.settle(0.35)
        T.find1(host, id: "monitor.children.more.0")?.press()
        T.settle(0.25)
        send(Key.down); send(Key.down)
        T.check(FooterContext.shared.current(.monitor)?.name == "Worker 1010", "查看更多后键盘可移动到第 10 项")
        send(Key.escape)
        T.check(FooterContext.shared.current(.monitor) == nil, "Esc 先取消进程选择")
        send(Key.escape)
        T.check(T.waitUntil(2) { T.find1(host, id: "monitor.showAllApps") == nil && T.find1(host, id: "proc.child.1001") == nil },
                "再次 Esc 返回完整应用排行")
    }
}
