// 2.20.0：诊断与工具页规则外部化，移除个人环境硬编码（浏览器、VPN、高内存忽略名单、虚拟机宿主机）。
import AppKit
import Foundation

struct DiagnosticConfig: Codable, Equatable {
    var browserKeywords: [String] = [
        "Chrome", "Edge", "Safari", "Firefox", "Arc",
        "豆包", "Doubao", "夸克", "Quark", "浏览器", "Browser",
    ]
    var vpnKeywords: [String] = [
        "VPN", "LetsVPN", "鹊桥", "Clash", "Surge", "Tailscale", "WireGuard", "OpenVPN",
    ]
    /// 用户自定义忽略列表（命中后不报高内存提醒、资源排行不显示「退出」按钮）
    var ignoredApps: [String] = []
    var highMemoryThresholdGB: Double = 2.5
    var vmBundleIDs: [String] = [
        "com.anthropic.claudefordesktop",
        "com.docker.docker",
        "com.utmapp.UTM",
        "com.parallels.desktop.console",
        "com.vmware.fusion",
    ]
}

enum DiagnosticRules {
    static let storageKey = "diagnostic.rules.v1"

    static func load(defaults: UserDefaults = .standard) -> DiagnosticConfig {
        guard let data = defaults.data(forKey: storageKey),
              let cfg = try? JSONDecoder().decode(DiagnosticConfig.self, from: data) else {
            return DiagnosticConfig()
        }
        return sanitized(cfg)
    }

    static func save(_ config: DiagnosticConfig, defaults: UserDefaults = .standard) {
        let clean = sanitized(config)
        if let data = try? JSONEncoder().encode(clean) {
            defaults.set(data, forKey: storageKey)
        }
    }

    static var current: DiagnosticConfig { load() }

    static func sanitized(_ config: DiagnosticConfig) -> DiagnosticConfig {
        var out = config
        let defaults = DiagnosticConfig()
        out.browserKeywords = cleanKeywords(out.browserKeywords)
        if out.browserKeywords.isEmpty { out.browserKeywords = defaults.browserKeywords }
        out.vpnKeywords = cleanKeywords(out.vpnKeywords)
        if out.vpnKeywords.isEmpty { out.vpnKeywords = defaults.vpnKeywords }
        out.ignoredApps = cleanKeywords(out.ignoredApps)
        out.vmBundleIDs = cleanKeywords(out.vmBundleIDs)
        if !out.highMemoryThresholdGB.isFinite || out.highMemoryThresholdGB < 0.5 {
            out.highMemoryThresholdGB = defaults.highMemoryThresholdGB
        }
        return out
    }

    private static func cleanKeywords(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in list {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted { out.append(trimmed) }
        }
        return out
    }

    static func isIgnored(_ name: String, config: DiagnosticConfig = current) -> Bool {
        config.ignoredApps.contains { !($0.isEmpty) && name.localizedCaseInsensitiveContains($0) }
    }

    static func isBrowser(_ name: String, config: DiagnosticConfig = current) -> Bool {
        guard !isIgnored(name, config: config) else { return false }
        return config.browserKeywords.contains { name.localizedCaseInsensitiveContains($0) }
    }

    static func isVPN(_ name: String, config: DiagnosticConfig = current) -> Bool {
        config.vpnKeywords.contains { name.localizedCaseInsensitiveContains($0) }
    }

    static func isHighMemory(_ memGB: Double, appName: String, config: DiagnosticConfig = current) -> Bool {
        memGB > config.highMemoryThresholdGB && !isBrowser(appName, config: config) && !isIgnored(appName, config: config)
    }

    static func vmOwnerApps(in running: [NSRunningApplication], config: DiagnosticConfig = current) -> [NSRunningApplication] {
        let targets = Set(config.vmBundleIDs.map { $0.lowercased() })
        return running.filter { app in
            guard let bid = app.bundleIdentifier?.lowercased() else { return false }
            return targets.contains(bid)
        }
    }
}

/// 2.23：诊断规则可视化状态容器，供设置页与 AppEnvironment 使用。
@MainActor
final class DiagnosticRulesStore: ObservableObject {
    static let shared = DiagnosticRulesStore()
    @Published private(set) var config: DiagnosticConfig
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.config = DiagnosticRules.load(defaults: defaults)
    }

    func setThreshold(_ gb: Double) {
        var next = config
        let clamped = min(16.0, max(0.5, gb))
        next.highMemoryThresholdGB = (clamped * 2).rounded() / 2
        commit(next)
    }

    @discardableResult
    func addIgnored(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var next = config
        if next.ignoredApps.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) { return false }
        next.ignoredApps.append(trimmed)
        commit(next)
        return true
    }

    func removeIgnored(_ name: String) {
        var next = config
        next.ignoredApps.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        commit(next)
    }

    func reset() {
        commit(DiagnosticConfig())
    }

    private func commit(_ next: DiagnosticConfig) {
        let clean = DiagnosticRules.sanitized(next)
        config = clean
        DiagnosticRules.save(clean, defaults: defaults)
    }
}
