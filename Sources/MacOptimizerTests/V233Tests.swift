import Foundation

@MainActor
enum V233Tests {
    static func tests() {
        MOTests.sec("2.33.0 实时监控全量候选、按应用聚合与 60 秒内存增长")

        let tracker = ProcGrowthTracker(windowSeconds: 60, gapResetSeconds: 15, minCoverageSeconds: 10)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let oldStart = t0.addingTimeInterval(-3600)

        let chromeApp = ProcOwner(name: "Chrome", bundlePath: "/Applications/Google Chrome.app", kind: .app)
        let chromeTab = ProcOwner(name: "Chrome", bundlePath: "/Applications/Google Chrome.app", kind: .tab)
        let chromeGPU = ProcOwner(name: "Chrome", bundlePath: "/Applications/Google Chrome.app", kind: .gpu)
        let safariApp = ProcOwner(name: "Safari", bundlePath: "/Applications/Safari.app", kind: .app)
        let safariTab = ProcOwner(name: "Safari", bundlePath: nil, kind: .tab)
        let sysA = ProcOwner(name: "mds_stores", bundlePath: nil, kind: .system)
        let sysB = ProcOwner(name: "WindowServer", bundlePath: nil, kind: .system)

        // 构造 10 个高 CPU 进程 + 1 个低 CPU 但内存大且持续增长的 Chrome 标签页
        func makeTick(step: Int) -> [RawProcSample] {
            var list: [RawProcSample] = []
            for i in 1...10 {
                let owner = ProcOwner(name: "Worker\(i)", bundlePath: "/Applications/Worker\(i).app", kind: .app)
                list.append(RawProcSample(pid: Int32(100 + i), startTime: oldStart, name: "Worker\(i)", path: "/Applications/Worker\(i).app/Contents/MacOS/Worker\(i)", owner: owner, cpu: Double(80 - i), memMB: 120))
            }
            // Chrome 三个子进程：低 CPU，但标签页每次增长 +30 MB
            list.append(RawProcSample(pid: 201, startTime: oldStart, name: "Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", owner: chromeApp, cpu: 3.0, memMB: 300, mainAppPid: 201))
            list.append(RawProcSample(pid: 202, startTime: oldStart, name: "Chrome Helper (Renderer)", path: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", owner: chromeTab, cpu: 1.5, memMB: 600 + Double(step * 40), mainAppPid: 201))
            list.append(RawProcSample(pid: 203, startTime: oldStart, name: "Chrome Helper (GPU)", path: "/Applications/Google Chrome.app/Contents/Frameworks/GPU.app/Contents/MacOS/GPU", owner: chromeGPU, cpu: 2.0, memMB: 250, mainAppPid: 201))
            // Safari 主进程 + WebKit 标签页（bundlePath 为 nil，仍应归并到 Safari）
            list.append(RawProcSample(pid: 301, startTime: oldStart, name: "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", owner: safariApp, cpu: 1.0, memMB: 180, mainAppPid: 301))
            list.append(RawProcSample(pid: 302, startTime: oldStart, name: "com.apple.WebKit.WebContent", path: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent", owner: safariTab, cpu: 0.5, memMB: 220))
            // 两个归属不明的系统进程：不应被错误合并
            list.append(RawProcSample(pid: 401, startTime: oldStart, name: "mds_stores", path: "/System/Library/Frameworks/CoreServices.framework/mds_stores", owner: sysA, cpu: 2.0, memMB: 90))
            list.append(RawProcSample(pid: 402, startTime: oldStart, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/WindowServer", owner: sysB, cpu: 5.0, memMB: 160))
            return list
        }

        // 连续采样 0s -> 6s -> 12s -> 18s -> 24s
        _ = tracker.record(samples: makeTick(step: 0), at: t0)
        let s6 = tracker.record(samples: makeTick(step: 1), at: t0.addingTimeInterval(6))
        MOTests.check(s6.processes.first(where: { $0.id == 202 })?.memDeltaMB == nil, "覆盖不足 10 秒时不伪造增长值（显示采集中）")

        _ = tracker.record(samples: makeTick(step: 2), at: t0.addingTimeInterval(12))
        _ = tracker.record(samples: makeTick(step: 3), at: t0.addingTimeInterval(18))
        let s24 = tracker.record(samples: makeTick(step: 4), at: t0.addingTimeInterval(24))

        // 1. 低 CPU 高内存增长不被截断
        let byGrowth = ProcGrowthTracker.filteredProcesses(from: s24.processes, sort: .memGrowth, query: "", limit: 8)
        MOTests.check(byGrowth.first?.id == 202, "低 CPU 但 60 秒增长最快的进程排在第一（不被 CPU 前 5 截断）", "got pid=\(byGrowth.first?.id ?? -1)")
        MOTests.check(abs((byGrowth.first?.memDeltaMB ?? 0) - 160) < 0.1, "60 秒增量计算准确（+160 MB）", "\(byGrowth.first?.memDeltaMB ?? -1)")

        // 2. 按应用聚合 + 子进程展开 + Safari 归并 + 独立系统进程不合并
        let groups = ProcGrowthTracker.groupedApps(from: s24.processes, sort: .memGrowth, query: "", limit: 20)
        MOTests.check(groups.first?.name == "Chrome", "按应用聚合后 Chrome 排在内存增长榜第一", groups.first?.name ?? "nil")
        MOTests.check(groups.first?.processCount == 3, "Chrome 聚合包含主进程 + 标签页 + GPU 共 3 个子进程", "\(groups.first?.processCount ?? 0)")
        MOTests.check(abs((groups.first?.memMB ?? 0) - (300 + 760 + 250)) < 0.1, "Chrome 聚合内存为子进程之和")
        MOTests.check(abs((groups.first?.memDeltaMB ?? 0) - 160) < 0.1, "Chrome 聚合 60 秒增长为子进程增量之和")

        let safariGroup = groups.first { $0.name == "Safari" }
        MOTests.check(safariGroup?.processCount == 2, "Safari WebKit 标签页正确归并到 Safari 应用行", "\(safariGroup?.processCount ?? 0)")

        let mdsGroup = groups.first { $0.name == "mds_stores" }
        let wsGroup = groups.first { $0.name == "WindowServer" }
        MOTests.check(mdsGroup?.isSingleProcess == true && wsGroup?.isSingleProcess == true && mdsGroup?.id != wsGroup?.id,
                      "归属不明的系统进程保留各自独立行，不强行合并")

        // 3. 列表内按名称和 PID 先筛选再截断
        let searchPid = ProcGrowthTracker.filteredProcesses(from: s24.processes, sort: .cpu, query: "202", limit: 8)
        MOTests.check(searchPid.count == 1 && searchPid[0].id == 202, "按 PID 筛选可找到原本在 CPU 榜单之外的进程")
        let searchApp = ProcGrowthTracker.groupedApps(from: s24.processes, sort: .cpu, query: "chrome", limit: 8)
        MOTests.check(searchApp.count == 1 && searchApp[0].name == "Chrome", "按应用名筛选忽略大小写且先筛选再截断")

        // 4. PID 复用保护 + 新启动进程不误报为内存猛增
        var tickReuse = makeTick(step: 5)
        let newStart = t0.addingTimeInterval(29)
        tickReuse.removeAll { $0.pid == 202 }
        tickReuse.append(RawProcSample(pid: 202, startTime: newStart, name: "NewTool", path: "/Applications/NewTool.app/Contents/MacOS/NewTool",
                                       owner: ProcOwner(name: "NewTool", bundlePath: "/Applications/NewTool.app", kind: .app), cpu: 1.0, memMB: 300))
        let s30 = tracker.record(samples: tickReuse, at: t0.addingTimeInterval(30))
        let reused = s30.processes.first { $0.id == 202 }
        MOTests.check(reused?.memDeltaMB == nil && reused?.isNewProcess == true,
                      "PID 复用或新启动进程不继承旧基线，也不误报为内存猛增")

        // 5. 休眠/隐藏超 15 秒间隔自动重置窗口基线
        let sGap = tracker.record(samples: makeTick(step: 6), at: t0.addingTimeInterval(80))
        MOTests.check(sGap.windowCoverage == 0 && sGap.processes.allSatisfy { $0.memDeltaMB == nil },
                      "采样中断超过阈值后自动重置窗口，不跨空缺计算虚假增量")

        // 6. 格式化口径
        MOTests.check(ProcGrowthTracker.formatDelta(nil, isNew: true) == "新启动", "新启动显示「新启动」")
        MOTests.check(ProcGrowthTracker.formatDelta(nil, isNew: false) == "采集中", "无样本显示「采集中」")
        MOTests.check(ProcGrowthTracker.formatDelta(150) == "+150 MB", "正增量格式化正确")
        MOTests.check(ProcGrowthTracker.formatDelta(1536) == "+1.50 GB", "GB 级增量格式化正确")
        MOTests.check(ProcGrowthTracker.formatDelta(-45) == "-45 MB", "负增量格式化正确")
    }
}
