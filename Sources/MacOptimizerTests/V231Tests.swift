import Foundation

@MainActor
enum V231Tests {
    static func tests() {
        MOTests.sec("2.31.0 图标体系统一与 DS.Icon 令牌")
        MOTests.check(DS.Icon.inline == 14 && DS.Icon.nav == 16 && DS.Icon.badge == 24 && DS.Icon.hero == 32,
                      "DS.Icon 4 档规范尺寸严格单调递增")
        let legacyNav: Set<String> = ["waveform.path.ecg.rectangle", "shield.lefthalf.filled"]
        MOTests.check(navPages.allSatisfy { !legacyNav.contains($0.icon) },
                      "侧栏已移除外框/半填充等不一致图标")
        MOTests.check(navPages.first(where: { $0.id == .monitor })?.icon == "waveform.path.ecg",
                      "实时监控使用精简波形图标")
        MOTests.check(navPages.first(where: { $0.id == .tool(.vpn) })?.icon == "lock.shield",
                      "网络与 VPN 使用统一盾牌线框图标")
        let cleanAction = QuickActionList.all().first(where: { $0.id == "act.clean" })
        MOTests.check(cleanAction?.symbol == "sparkles", "快捷擦屏使用简洁 sparkles 图标")
    }
}
