// 克制的 Pro 升级弹窗（1 个 App 替代 5 个付费软件）与设置页授权管理卡片
import SwiftUI
import AppKit

struct ProPaywallView: View {
    @ObservedObject var license = LicenseManager.shared
    @State private var keyInput = ""
    let onClose: () -> Void

    private var replacements: [(name: String, replaces: String, symbol: String, tint: Color)] {
        [
            (L.text("实时监控 + 60 秒内存泄漏追踪", "Live Monitor + 60s Leak Tracking"), "iStat Menus", "waveform.path.ecg", DS.metric.cpu),
            (L.text("深度开发 / AI 缓存清理 + 卸载", "Deep Dev/AI Cache Clean + Uninstall"), "CleanMyMac", "trash", DS.metric.disk),
            (L.text("原生 SMC 电池充电上限保护", "Native SMC Battery Charge Limit"), "AlDente Pro", "battery.75", DS.metric.battery),
            (L.text("外接屏 DDC/CI 硬件亮度控制", "External Display DDC/CI Control"), "MonitorControl", "display", DS.metric.gpu),
            (L.text("带鱼屏分区 + 一键工作场景", "Ultrawide Zones + Work Scenes"), "Rectangle Pro", "rectangle.split.3x1", accent),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                AppBrandIcon(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.text("解锁 Mac 一键优化 Pro", "Unlock Mac Optimizer Pro"))
                        .font(DS.title())
                    Text(L.text("1 个纯原生 App，替代 5 个常驻付费工具 · 零遥测 · 一次买断 / 全家桶通用",
                                "1 native Swift app replacing 5 paid utilities · Zero telemetry · Single or Yost Suite license"))
                        .font(DS.sub()).foregroundColor(DS.text.secondary)
                }
                Spacer()
                Button(L.text("稍后再说", "Later")) { onClose() }
                    .buttonStyle(PillButton(filled: false))
                    .accessibilityIdentifier("paywall.close")
            }

            if let feat = license.paywallFeature {
                HStack(spacing: 10) {
                    IconBadge(symbol: feat.symbol, tint: accent, size: DS.Icon.badge)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(feat.title).font(DS.body(.semibold))
                        Text(feat.subtitle).font(DS.sub()).foregroundColor(DS.text.secondary)
                    }
                    Spacer()
                    StatusPill(title: "Pro", tint: accent)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).fill(accent.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: DS.r.card, style: .continuous).strokeBorder(accent.opacity(0.25), lineWidth: 1))
            }

            InsetGroup(
                title: L.text("1 个 App 替代 5 个付费软件", "1 App Replaces 5 Paid Tools"),
                sub: L.text("基础监控、单次卡顿诊断与清理预览永久免费；Pro 解锁全部硬件控制、泄漏止血与一键场景。",
                            "Core monitoring, one-shot lag diagnosis, and cleanup preview are free forever.")
            ) {
                ForEach(Array(replacements.enumerated()), id: \.offset) { idx, item in
                    if idx > 0 { Hairline().padding(.leading, 38) }
                    SettingRow(symbol: item.symbol, tint: item.tint, title: item.name, sub: L.text("替代 \(item.replaces)", "Replaces \(item.replaces)")) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(DS.body())
                            .foregroundColor(DS.text.good)
                    }
                }
            }

            InsetGroup(title: L.text("已有激活码？", "Already have a license key?")) {
                HStack(spacing: 8) {
                    TextField(L.text("粘贴单品或 Yost Suite 全家桶激活码", "Paste single-app or Yost Suite license key"), text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("paywall.keyInput")
                    Button {
                        Task {
                            if await license.activate(rawKey: keyInput) {
                                keyInput = ""
                                onClose()
                            }
                        }
                    } label: {
                        Text(license.busy ? L.text("激活中…", "Activating…") : L.text("激活", "Activate"))
                    }
                    .buttonStyle(PillButton())
                    .disabled(license.busy || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("paywall.activate")
                }
                .padding(.horizontal, 8).padding(.vertical, 6)

                if !license.statusNote.isEmpty {
                    StateLine(kind: license.statusKind, text: license.statusNote, id: "paywall.state")
                        .padding(.horizontal, 8).padding(.bottom, 6)
                }
            }

            HStack(spacing: 10) {
                Button {
                    NSWorkspace.shared.open(license.config.purchaseURL)
                } label: {
                    Label(L.text("前往购买 Pro / 全家桶", "Buy Pro / Yost Suite"), systemImage: "cart")
                }
                .buttonStyle(PillButton())
                .accessibilityIdentifier("paywall.buy")

                Spacer()
                Text(L.text("支持 14 天离线宽限，断网不弹窗", "14-day offline grace period included"))
                    .font(DS.cap()).foregroundColor(DS.text.secondary)
            }
        }
        .padding(20)
        .frame(width: 580)
        .background(DS.window)
    }
}

struct SettingsLicenseSection: View {
    @ObservedObject var license = LicenseManager.shared
    @State private var keyInput = ""

    var body: some View {
        InsetGroup(
            title: L.text("授权与激活（Pro）", "License & Activation (Pro)"),
            sub: L.text("支持 Mac 一键优化单品激活码或 Yost Suite 全家桶激活码；本地钥匙串加密保存，支持 14 天离线宽限。",
                        "Supports Mac Optimizer Pro and Yost Suite keys. Stored in Keychain with 14-day offline grace.")
        ) {
            SettingRow(
                symbol: license.isProUnlocked ? "checkmark.seal.fill" : "key.fill",
                tint: license.isProUnlocked ? good : accent,
                title: L.text("当前版本：\(license.activePlan.displayName)", "Current Plan: \(license.activePlan.displayName)"),
                sub: statusDetail
            ) {
                HStack(spacing: 6) {
                    if license.record != nil {
                        Button(L.text("刷新校验", "Validate")) {
                            Task { await license.validateIfNeeded(force: true) }
                        }
                        .buttonStyle(PillButton(filled: false))
                        .disabled(license.busy)
                        .accessibilityIdentifier("license.validate")

                        Button(L.text("解绑本机", "Deactivate")) {
                            Task { await license.deactivate() }
                        }
                        .buttonStyle(PillButton(filled: false))
                        .disabled(license.busy)
                        .accessibilityIdentifier("license.deactivate")
                    } else {
                        Button(L.text("升级 / 对比", "Compare & Upgrade")) {
                            license.openPaywall()
                        }
                        .buttonStyle(PillButton())
                        .accessibilityIdentifier("license.upgrade")
                    }
                }
            }

            if license.record == nil {
                Hairline().padding(.leading, 38)
                HStack(spacing: 8) {
                    TextField(L.text("输入激活码（单品 / 全家桶）", "Enter license key"), text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("license.input")
                    Button(license.busy ? L.text("激活中…", "Activating…") : L.text("激活", "Activate")) {
                        Task {
                            if await license.activate(rawKey: keyInput) { keyInput = "" }
                        }
                    }
                    .buttonStyle(PillButton(filled: false))
                    .disabled(license.busy || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("license.activate")
                }
                .padding(.leading, 38).padding(.trailing, 8).padding(.vertical, 6)
            }

            if !license.statusNote.isEmpty {
                StateLine(kind: license.statusKind, text: license.statusNote, id: "license.state")
                    .padding(.leading, 38).padding(.trailing, 8).padding(.bottom, 6)
            }
        }
    }

    private var statusDetail: String {
        if let rec = license.record {
            let email = rec.customerEmail.isEmpty ? rec.maskedKey() : "\(rec.customerEmail) · \(rec.maskedKey())"
            if let days = license.offlineGraceRemainingDays {
                return L.text("\(email) · 离线宽限剩余 \(days) 天", "\(email) · \(days)d offline grace left")
            }
            return email
        }
        if LicenseManager.buildUnlocked {
            return L.text("当前为开发 / 测试解锁构建，已开放全部 Pro 能力", "Unlocked for development / automated testing")
        }
        return L.text("基础监控、卡顿诊断与清理预览永久免费；升级解锁全部 Pro 能力", "Core features free forever; upgrade to unlock Pro features")
    }
}
