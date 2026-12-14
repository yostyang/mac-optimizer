// 2.33.0 实时监控进程全量候选采样、按应用聚合与近 60 秒内存增长追踪（只读、零新增权限）
import Foundation
import AppKit
import SwiftUI
import Darwin

/// 单次原始进程采样输入（便于纯逻辑单元测试）
struct RawProcSample: Equatable, Sendable {
    let pid: Int32
    let startTime: Date?
    let name: String
    let path: String
    let owner: ProcOwner
    let cpu: Double
    let memMB: Double
    let mainAppPid: Int32?

    init(pid: Int32, startTime: Date?, name: String, path: String, owner: ProcOwner, cpu: Double, memMB: Double, mainAppPid: Int32? = nil) {
        self.pid = pid
        self.startTime = startTime
        self.name = name
        self.path = path
        self.owner = owner
        self.cpu = cpu
        self.memMB = memMB
        self.mainAppPid = mainAppPid
    }
}

/// 带 60 秒内存增量与归属信息的进程样本
struct ProcSample: Identifiable, Equatable, Sendable {
    let id: Int32
    let startTime: Date?
    let identityKey: String
    let name: String
    let path: String
    let owner: ProcOwner
    let cpu: Double
    let memMB: Double
    let memDeltaMB: Double?
    let coverageSeconds: TimeInterval
    let isNewProcess: Bool
    let mainAppPid: Int32?

    var procInfo: ProcInfo { ProcInfo(id: id, name: name, cpu: cpu, memMB: memMB) }

    /// 进程类型短标签（用于应用展开后的子进程说明）
    var roleLabel: String {
        switch owner.kind {
        case .app: return "主进程"
        case .tab: return "标签页"
        case .gpu: return "图形进程"
        case .helper: return "辅助进程"
        case .system: return "系统 / 独立进程"
        }
    }
}

/// 按应用聚合后的排行行（归属不明的进程保持独立行）
struct AppProcGroup: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundlePath: String?
    let iconPid: Int32
    let cpu: Double
    let memMB: Double
    let memDeltaMB: Double?
    let coverageSeconds: TimeInterval
    let hasNewProcess: Bool
    var children: [ProcSample]
    var membersChanged = false

    func matchingChildren(_ query: String) -> [ProcSample] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        return children.filter { String($0.id).contains(term) || $0.name.localizedCaseInsensitiveContains(term) }
    }

    // 命中进程时自动定位。所有操作与屏幕共享同一份子列表。
    func visibleChildren(query: String, expanded: Bool, showAll: Bool, limit: Int = 8) -> [ProcSample] {
        guard !isSingleProcess else { return [] }
        let matches = matchingChildren(query)
        if !matches.isEmpty {
            if let exact = matches.first(where: { String($0.id) == query.trimmingCharacters(in: .whitespacesAndNewlines) }) {
                return [exact]
            }
            return matches
        }
        guard expanded else { return [] }
        return showAll ? children : Array(children.prefix(limit))
    }

    /// 仅包含 1 个独立进程且非多进程应用聚合
    var isSingleProcess: Bool { children.count == 1 }
    var processCount: Int { children.count }
}

/// 实时监控进程列表排序维度
enum ProcSort: String, CaseIterable, Equatable, Sendable {
    case cpu
    case memory
    case memGrowth

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .memGrowth: return "内存变化"
        }
    }
}

/// 实时监控列表视图维度
enum ProcViewMode: String, CaseIterable, Equatable, Sendable {
    case processes
    case applications

    var title: String {
        switch self {
        case .processes: return "按进程"
        case .applications: return "按应用"
        }
    }
}

/// 实时监控完整进程候选快照
struct ProcSnapshot: Equatable, Sendable {
    var processes: [ProcSample] = []
    var apps: [AppProcGroup] = []
    var windowCoverage: TimeInterval = 0
    var sampleCount: Int = 0
    var updatedAt: Date? = nil

    // 管理页只看普通应用。先限定范围，最后才取前 15 名。
    func resourceApps(paths: Set<String>) -> [AppProcGroup] {
        let regular = apps.filter { group in group.bundlePath.map(paths.contains) == true }
        return ProcGrowthTracker.groupedApps(from: regular, sort: .memory, query: "", limit: 15)
    }

    var growthLeader: AppProcGroup? {
        apps.filter { $0.bundlePath != nil && ($0.memDeltaMB ?? 0) >= 1 }
            .max { ($0.memDeltaMB ?? 0) < ($1.memDeltaMB ?? 0) }
    }
}

/// 前台 60 秒内存增量追踪器（严格按 PID + 启动时间追踪；采样中断超阈值自动重置基线）
final class ProcGrowthTracker: @unchecked Sendable {
    struct Point: Sendable {
        let time: Date
        let memMB: Double
    }

    let windowSeconds: TimeInterval
    let gapResetSeconds: TimeInterval
    let minCoverageSeconds: TimeInterval

    private var history: [String: [Point]] = [:]
    private var members: [String: Set<String>] = [:]
    private var changedAt: [String: Date] = [:]
    private var times: [Date] = []
    private var lastSampleAt: Date?
    private var sampleCount = 0

    init(windowSeconds: TimeInterval = 60, gapResetSeconds: TimeInterval = 15, minCoverageSeconds: TimeInterval = 10) {
        self.windowSeconds = windowSeconds
        self.gapResetSeconds = gapResetSeconds
        self.minCoverageSeconds = minCoverageSeconds
    }

    func reset() {
        history.removeAll()
        members.removeAll()
        changedAt.removeAll()
        times.removeAll()
        lastSampleAt = nil
        sampleCount = 0
    }

    // 同一时间窗的两个端点。应用用整组总量，进程用自己的驻留量。
    private func change(_ key: String, mb: Double, now: Date, cutoff: Date) -> (Double?, TimeInterval) {
        var points = history.removeValue(forKey: key) ?? []
        points.append(Point(time: now, memMB: mb))
        if let first = points.first, first.time < cutoff { points.removeAll { $0.time < cutoff } }
        history[key] = points
        let baseline = points[0]
        let coverage = now.timeIntervalSince(baseline.time)
        return (coverage >= minCoverageSeconds ? mb - baseline.memMB : nil, coverage)
    }

    func record(samples: [RawProcSample], at now: Date = Date()) -> ProcSnapshot {
        // 睡眠、锁屏或窗口隐藏后恢复，避免跨空缺计算虚假增量
        if let last = lastSampleAt, now.timeIntervalSince(last) > gapResetSeconds || now < last {
            reset()
        }
        if samples.isEmpty { reset(); return ProcSnapshot(updatedAt: now) }
        lastSampleAt = now
        sampleCount += 1

        let cutoff = now.addingTimeInterval(-windowSeconds)
        times.append(now)
        times.removeAll { $0 < cutoff }
        var aliveKeys = Set<String>()
        var out: [ProcSample] = []
        out.reserveCapacity(samples.count)

        for raw in samples {
            let key = ProcIdentity.key(pid: raw.pid, start: raw.startTime)
            aliveKeys.insert(key)

            let age = raw.startTime.map { now.timeIntervalSince($0) }
            let isNew = age.map { $0 >= 0 && $0 < minCoverageSeconds } ?? false
            let (delta, coverage) = change(key, mb: raw.memMB, now: now, cutoff: cutoff)

            out.append(ProcSample(
                id: raw.pid,
                startTime: raw.startTime,
                identityKey: key,
                name: raw.name,
                path: raw.path,
                owner: raw.owner,
                cpu: raw.cpu,
                memMB: raw.memMB,
                memDeltaMB: isNew ? nil : delta,
                coverageSeconds: min(windowSeconds, coverage),
                isNewProcess: isNew,
                mainAppPid: raw.mainAppPid
            ))
        }

        let apps = aggregate(out, now: now, cutoff: cutoff, alive: &aliveKeys)
        if history.count > aliveKeys.count {
            history = history.filter { aliveKeys.contains($0.key) }
        }
        return ProcSnapshot(processes: out, apps: apps, windowCoverage: now.timeIntervalSince(times[0]),
                            sampleCount: sampleCount, updatedAt: now)
    }

    // MARK: - 纯筛选、排序与聚合查询（先全量筛选/排序，再截取可见行）

    static func filteredProcesses(from processes: [ProcSample], sort: ProcSort, query: String, limit: Int) -> [ProcSample] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched: [ProcSample]
        if q.isEmpty {
            matched = processes
        } else {
            if let pid = Int32(q), let exact = processes.first(where: { $0.id == pid }) {
                return limit > 0 ? [exact] : []
            }
            matched = processes.filter { p in
                p.name.lowercased().contains(q)
                    || p.owner.name.lowercased().contains(q)
                    || String(p.id).contains(q)
            }
        }
        let sorted = matched.sorted { lhs, rhs in compare(lhs, rhs, by: sort) }
        return Array(sorted.prefix(max(0, limit)))
    }

    private func aggregate(_ processes: [ProcSample], now: Date, cutoff: Date, alive: inout Set<String>) -> [AppProcGroup] {
        // 先找出已存在的 Safari 主包路径，便于把 Safari 的 WebKit 标签页归并到同一个 Safari 应用行
        let safariBundle = processes.first { $0.owner.name == "Safari" && $0.owner.bundlePath != nil }?.owner.bundlePath

        var buckets: [String: (name: String, bundlePath: String?, items: [ProcSample])] = [:]
        for p in processes {
            let groupKey: String
            let groupName: String
            let bundlePath: String?
            if let bp = p.owner.bundlePath {
                groupKey = "app:\(bp)"
                groupName = p.owner.name
                bundlePath = bp
            } else if p.owner.kind == .tab && p.owner.name == "Safari" {
                groupKey = safariBundle.map { "app:\($0)" } ?? "app:Safari"
                groupName = "Safari"
                bundlePath = safariBundle
            } else {
                // 归属不明的系统/独立进程不强行合并，保留独立行
                groupKey = "standalone:\(p.identityKey)"
                groupName = p.name
                bundlePath = nil
            }
            var bucket = buckets[groupKey] ?? (groupName, bundlePath, [])
            bucket.items.append(p)
            buckets[groupKey] = bucket
        }

        var groups: [AppProcGroup] = []
        var nextMembers: [String: Set<String>] = [:]
        groups.reserveCapacity(buckets.count)
        for (key, bucket) in buckets {
            let items = bucket.items
            let totalMem = items.reduce(0.0) { $0 + $1.memMB }
            let totalCPU = items.reduce(0.0) { $0 + $1.cpu }
            let main = items.first { $0.owner.kind == .app }
            let icon = main ?? items.max(by: { $0.memMB < $1.memMB }) ?? items[0]
            var delta = icon.memDeltaMB
            var coverage = icon.coverageSeconds
            var changed = false
            if key.hasPrefix("app:") {
                let ids = Set(items.map(\.identityKey))
                nextMembers[key] = ids
                alive.insert(key)
                if let previous = members[key], previous != ids {
                    // 没有延续的成员时，不把同路径应用重启前的用量作为基线。
                    if previous.isDisjoint(with: ids) {
                        history[key] = nil
                        changedAt[key] = nil
                    } else { changedAt[key] = now }
                }
                (delta, coverage) = change(key, mb: totalMem, now: now, cutoff: cutoff)
                changed = changedAt[key].map { $0 > now.addingTimeInterval(-coverage) } ?? false
            }
            groups.append(AppProcGroup(id: key, name: bucket.name, bundlePath: bucket.bundlePath,
                iconPid: icon.id, cpu: totalCPU, memMB: totalMem, memDeltaMB: delta,
                coverageSeconds: coverage, hasNewProcess: items.allSatisfy(\.isNewProcess),
                children: items, membersChanged: changed))
        }
        members = nextMembers
        changedAt = changedAt.filter { nextMembers[$0.key] != nil && $0.value >= cutoff }
        return groups
    }

    static func groupedApps(from apps: [AppProcGroup], sort: ProcSort, query: String, limit: Int) -> [AppProcGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pid = Int32(q), let exact = apps.first(where: { $0.children.contains { $0.id == pid } }) {
            return limit > 0 ? [exact] : []
        }
        let matched = apps.filter { group in
            q.isEmpty || group.name.localizedCaseInsensitiveContains(q) || !group.matchingChildren(q).isEmpty
        }
        return matched.sorted { compare($0, $1, by: sort) }.prefix(max(0, limit)).map { group in
            var copy = group
            copy.children.sort { compare($0, $1, by: sort) }
            return copy
        }
    }

    private static func compare(_ a: ProcSample, _ b: ProcSample, by sort: ProcSort) -> Bool {
        switch sort {
        case .cpu:
            if a.cpu != b.cpu { return a.cpu > b.cpu }
            if a.memMB != b.memMB { return a.memMB > b.memMB }
            return a.id < b.id
        case .memory:
            if a.memMB != b.memMB { return a.memMB > b.memMB }
            if a.cpu != b.cpu { return a.cpu > b.cpu }
            return a.id < b.id
        case .memGrowth:
            switch (a.memDeltaMB, b.memDeltaMB) {
            case let (da?, db?):
                if da != db { return da > db }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }
            if a.memMB != b.memMB { return a.memMB > b.memMB }
            if a.cpu != b.cpu { return a.cpu > b.cpu }
            return a.id < b.id
        }
    }

    private static func compare(_ a: AppProcGroup, _ b: AppProcGroup, by sort: ProcSort) -> Bool {
        switch sort {
        case .cpu:
            if a.cpu != b.cpu { return a.cpu > b.cpu }
            if a.memMB != b.memMB { return a.memMB > b.memMB }
            return a.name == b.name ? a.id < b.id : a.name < b.name
        case .memory:
            if a.memMB != b.memMB { return a.memMB > b.memMB }
            if a.cpu != b.cpu { return a.cpu > b.cpu }
            return a.name == b.name ? a.id < b.id : a.name < b.name
        case .memGrowth:
            switch (a.memDeltaMB, b.memDeltaMB) {
            case let (da?, db?):
                if da != db { return da > db }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }
            if a.memMB != b.memMB { return a.memMB > b.memMB }
            if a.cpu != b.cpu { return a.cpu > b.cpu }
            return a.id < b.id
        }
    }

    /// 格式化 60 秒内存增量，样本不足或新启动时不伪造 0
    static func formatDelta(_ deltaMB: Double?, isNew: Bool = false) -> String {
        guard let d = deltaMB else { return isNew ? "新启动" : "采集中" }
        let absD = abs(d)
        if absD < 1 { return "0 MB" }
        let sign = d > 0 ? "+" : "-"
        if absD >= 1024 { return String(format: "%@%.2f GB", sign, absD / 1024) }
        return String(format: "%@%.0f MB", sign, absD)
    }

    /// 内存增长状态色：仅明显持续增长时提示注意/警告
    static func deltaColor(_ deltaMB: Double?) -> Color {
        guard let d = deltaMB else { return DS.text.secondary }
        if d >= 150 { return bad }
        if d >= 40 { return warn }
        if d <= -40 { return good }
        return DS.text.secondary
    }
}
