// 2.20.0：诊断规则外部化、去硬编码与死代码清理自检。
import Foundation

@MainActor
enum V220Tests {
    static func tests() {
        typealias T = MOTests

        T.sec("2.20.0 诊断规则外部化与去硬编码")
        let defaults = DiagnosticConfig()
        T.check(defaults.ignoredApps.isEmpty, "默认忽略名单为空，不再硬编码个人应用")
        T.check(DiagnosticRules.isBrowser("Google Chrome", config: defaults), "默认识别常见浏览器")
        T.check(DiagnosticRules.isBrowser("工作 Chrome", config: defaults), "不再硬编码排除含「工作」的浏览器名称")
        T.check(DiagnosticRules.isHighMemory(3.2, appName: "Grok", config: defaults), "不再硬编码豁免 Grok 的高内存提示")
        T.check(!DiagnosticRules.isHighMemory(2.0, appName: "Xcode", config: defaults), "低于阈值的应用不报高内存")
        T.check(!DiagnosticRules.isHighMemory(4.0, appName: "Safari", config: defaults), "浏览器不在高内存单独提醒里重复列出")
        T.check(DiagnosticRules.isVPN("LetsVPN", config: defaults) && DiagnosticRules.isVPN("Clash Verge", config: defaults) && DiagnosticRules.isVPN("Tailscale", config: defaults), "统一 VPN 关键词表覆盖主流客户端")

        let suite = "mo.v220.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }

        var custom = DiagnosticConfig()
        custom.ignoredApps = ["  Grok ", "grok", "工作浏览器", ""]
        custom.highMemoryThresholdGB = 4.0
        custom.browserKeywords = []
        DiagnosticRules.save(custom, defaults: ud)
        let loaded = DiagnosticRules.load(defaults: ud)
        T.check(loaded.ignoredApps == ["Grok", "工作浏览器"], "自定义忽略名单去重并修剪空白")
        T.check(!loaded.browserKeywords.isEmpty, "浏览器关键词被清空时自动回退默认表")
        T.check(loaded.highMemoryThresholdGB == 4.0, "自定义高内存阈值持久化生效")
        T.check(!DiagnosticRules.isHighMemory(5.0, appName: "Grok Desktop", config: loaded), "加入自定义忽略名单后不再报高内存")
        T.check(!DiagnosticRules.isBrowser("工作浏览器", config: loaded), "加入忽略名单的浏览器不参与多浏览器冲突提示")
        T.check(!DiagnosticRules.isHighMemory(3.5, appName: "Xcode", config: loaded) && DiagnosticRules.isHighMemory(4.5, appName: "Xcode", config: loaded), "按自定义阈值判定高内存")

        var invalid = DiagnosticConfig()
        invalid.highMemoryThresholdGB = 0.1
        T.check(DiagnosticRules.sanitized(invalid).highMemoryThresholdGB == DiagnosticConfig().highMemoryThresholdGB, "过低或非法阈值自动回退默认值")
    }
}
