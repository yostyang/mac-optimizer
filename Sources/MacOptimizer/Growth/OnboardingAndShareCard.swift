// P1-2：Higgsfield 式“30 秒见效首次欢迎卡”与“可分享优化战报卡片（ImageRenderer 复制到剪贴板）”
import SwiftUI
import AppKit

// MARK: - 首次启动 30 秒体验状态
struct HeavyAppSnapshot: Identifiable, Equatable, Sendable {
    let id: Int32
    let name: String
    let memMB: Double
    let category: String
}

enum OnboardingScanner {
    private static let aiKeywords = ["claude", "cursor", "windsurf", "code", "copilot", "ollama", "lm studio", "antigravity", "trae", "zed"]
    private static let browserKeywords = ["chrome", "safari", "arc", "firefox", "edge", "brave", "dia", "atlas", "comet", "webkit"]

    static func classify(_ name: String) -> String? {
        let low = name.lowercased()
        if aiKeywords.contains(where: { low.contains($0) }) { return L.text("AI / IDE", "AI / IDE") }
        if browserKeywords.contains(where: { low.contains($0) }) { return L.text("浏览器", "Browser") }
        return nil
    }

    @MainActor
    static func scanTopHeavyApps(limit: Int = 4) -> [HeavyAppSnapshot] {
        let procs = ProcScan.all()
        var grouped: [String: (pid: Int32, memMB: Double, cat: String)] = [:]
        for p in procs where p.memMB >= 80 {
            let cat = classify(p.name) ?? L.text("高频应用", "Active App")
            let key = p.name
            if let prev = grouped[key] {
                grouped[key] = (prev.pid, prev.memMB + p.memMB, prev.cat)
            } else {
                grouped[key] = (p.pid, p.memMB, cat)
            }
        }
        return grouped
            .map { HeavyAppSnapshot(id: $0.value.pid, name: $0.key, memMB: $0.value.memMB, category: $0.value.cat) }
            .sorted { a, b in
                let aPriority = a.category != L.text("高频应用", "Active App")
                let bPriority = b.category != L.text("高频应用", "Active App")
                if aPriority != bPriority { return aPriority }
                return a.memMB > b.memMB
            }
            .prefix(limit)
            .map { $0 }
    }
}

@MainActor
final class OnboardingStore: ObservableObject {
    static let shared = OnboardingStore()
    static let completedKey = "mo.onboardingCompleted.v1"

    @Published var shouldShow = false
    @Published private(set) var heavyApps: [HeavyAppSnapshot] = []

    func checkOnLaunch(defaults: UserDefaults = .standard) {
        guard !MOTests.active else { return }
        if !defaults.bool(forKey: Self.completedKey) {
            heavyApps = OnboardingScanner.scanTopHeavyApps()
            shouldShow = true
        }
    }

    func complete(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: Self.completedKey)
        shouldShow = false
    }

    func reopen() {
        heavyApps = OnboardingScanner.scanTopHeavyApps()
        shouldShow = true
    }

    func reopenForPreview() { reopen() }
}

struct FirstRunWelcomeSheet: View {
    @ObservedObject var store = OnboardingStore.shared
    let onGoClean: () -> Void
    let onGoScenes: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AppBrandIcon(size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.text("欢迎使用 Mac 一键优化", "Welcome to Mac Optimizer"))
                        .font(DS.title())
                    Text(L.text("不重启解决 AI IDE 与 4K 外接屏卡顿 · 纯本地零遥测",
                                "Fix Mac lag under AI IDEs & 4K monitors — without restarting."))
                        .font(DS.sub()).foregroundColor(DS.text.secondary)
                }
                Spacer()
            }

            InsetGroup(
                title: L.text("30 秒初检：当前最吃内存的 AI / 浏览器进程", "30-Second Check: Top Memory-Hungry AI & Browser Apps"),
                sub: L.text("以下为本机实时只读采样，不做任何自动退出或删除。", "Live local read-only snapshot. Nothing is closed or deleted automatically.")
            ) {
                if store.heavyApps.isEmpty {
                    StateLine(kind: .empty, text: L.text("当前内存占用非常轻快", "Memory usage looks light right now"), id: "onboarding.empty")
                        .padding(6)
                } else {
                    ForEach(Array(store.heavyApps.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { Hairline().padding(.leading, 38) }
                        SettingRow(
                            symbol: item.category == L.text("浏览器", "Browser") ? "globe" : "cpu",
                            tint: item.memMB >= 1024 ? warn : accent,
                            title: item.name,
                            sub: item.category
                        ) {
                            Text(Fmt.mem(item.memMB))
                                .font(DS.num(13, .semibold))
                                .foregroundColor(item.memMB >= 1024 ? DS.text.warn : .primary)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.complete()
                    onGoClean()
                } label: {
                    Label(L.text("一键扫描开发 / AI 缓存", "Scan Dev & AI Caches"), systemImage: "sparkles")
                }
                .buttonStyle(PillButton())
                .accessibilityIdentifier("onboarding.clean")

                Button {
                    store.complete()
                    onGoScenes()
                } label: {
                    Label(L.text("体验一键工作场景", "Try Work Scenes"), systemImage: "rectangle.split.3x1")
                }
                .buttonStyle(PillButton(filled: false))
                .accessibilityIdentifier("onboarding.scenes")

                Spacer()

                Button(L.text("直接进入主界面", "Continue")) {
                    store.complete()
                }
                .buttonStyle(PillButton(filled: false))
                .accessibilityIdentifier("onboarding.skip")
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(DS.window)
    }
}

// MARK: - 可分享“优化战报卡片”
struct OptimizationReport: Equatable, Sendable {
    enum Kind: String, Sendable {
        case clean
        case memoryRelief
    }

    let kind: Kind
    let headlineValue: String
    let headlineLabel: String
    let beforeMetric: String
    let afterMetric: String
    let detailLine: String
    let deviceLine: String
    let generatedAt: Date

    @MainActor
    static func fromCleanup(freedBytes: Int64, itemCount: Int, snapshot: Snapshot? = nil) -> OptimizationReport {
        let snap = snapshot ?? Monitor.shared.s
        let freedStr = ByteCountFormatter.string(fromByteCount: max(0, freedBytes), countStyle: .file)
        let beforeFree = max(0, snap.diskFreeGB - Double(freedBytes) / 1_000_000_000)
        let afterFree = snap.diskFreeGB
        let dev = [snap.chip.isEmpty ? "Apple Silicon" : snap.chip,
                   snap.osVersion.isEmpty ? "macOS" : snap.osVersion].joined(separator: " · ")
        return OptimizationReport(
            kind: .clean,
            headlineValue: freedStr,
            headlineLabel: L.text("本次安全释放磁盘空间（已移入废纸篓）", "Safely Reclaimed Disk Space (Moved to Trash)"),
            beforeMetric: String(format: L.text("清理前可用 %.1f GB", "Before %.1f GB free"), beforeFree),
            afterMetric: String(format: L.text("清理后可用 %.1f GB", "After %.1f GB free"), afterFree),
            detailLine: L.text("共处理 \(itemCount) 项缓存与冗余文件 · 全程可从废纸篓撤销", "Cleaned \(itemCount) cache items · Fully reversible from Trash"),
            deviceLine: dev,
            generatedAt: Date()
        )
    }

    @MainActor
    static func fromStats(stats: CleanStats? = nil, snapshot: Snapshot? = nil) -> OptimizationReport {
        let stats = stats ?? CleanStats.shared
        let snapshot = snapshot ?? Monitor.shared.s
        let freedMB = max(stats.freedMB, 0)
        let memStr = freedMB > 0 ? Fmt.mem(freedMB) : String(format: "%.1f GiB", snapshot.memUsedGB)
        let dev = [snapshot.chip.isEmpty ? "Apple Silicon" : snapshot.chip,
                   snapshot.osVersion.isEmpty ? "macOS" : snapshot.osVersion].joined(separator: " · ")
        return OptimizationReport(
            kind: .memoryRelief,
            headlineValue: memStr,
            headlineLabel: freedMB > 0
                ? L.text("累计一键止血释放内存", "Total Memory Reclaimed Without Restarting")
                : L.text("当前实时内存占用快照", "Live Mac Memory Snapshot"),
            beforeMetric: String(format: L.text("当前已用 %.1f GiB", "Used %.1f GiB"), snapshot.memUsedGB),
            afterMetric: String(format: L.text("健康分 %d / 100", "Health %d / 100"), snapshot.health.score),
            detailLine: L.text("累计优化 \(stats.optimized) 项 · 安全退出 \(stats.quitApps) 个高占用应用", "\(stats.optimized) optimizations · \(stats.quitApps) heavy apps safely closed"),
            deviceLine: dev,
            generatedAt: Date()
        )
    }
}

struct OptimizationReportCardView: View {
    let report: OptimizationReport
    var darkTheme: Bool = true

    var body: some View {
        let bgTop = darkTheme ? Color(red: 0.11, green: 0.12, blue: 0.19) : Color(red: 0.96, green: 0.97, blue: 1.0)
        let bgBot = darkTheme ? Color(red: 0.16, green: 0.14, blue: 0.28) : Color(red: 0.91, green: 0.92, blue: 0.98)
        let primaryText = darkTheme ? Color.white : Color(red: 0.10, green: 0.11, blue: 0.18)
        let secondaryText = darkTheme ? Color.white.opacity(0.72) : Color(red: 0.35, green: 0.36, blue: 0.45)
        let pillBg = darkTheme ? Color.white.opacity(0.10) : Color.black.opacity(0.06)

        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                IconBadge(symbol: report.kind == .clean ? "sparkles" : "waveform.path.ecg", tint: accent, size: DS.Icon.hero)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.text("Mac 一键优化 · 优化战报", "Mac Optimizer · Optimization Report"))
                        .font(DS.body(.semibold))
                        .foregroundColor(primaryText)
                    Text(report.deviceLine)
                        .font(DS.cap())
                        .foregroundColor(secondaryText)
                }
                Spacer()
                Text(report.generatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(DS.cap())
                    .foregroundColor(secondaryText)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(pillBg))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(report.headlineValue)
                    .font(.system(size: 44, weight: .bold, design: .rounded))   // 数字
                    .foregroundColor(darkTheme ? Color(red: 0.56, green: 0.94, blue: 0.72) : Color(red: 0.03, green: 0.46, blue: 0.31))
                Text(report.headlineLabel)
                    .font(DS.body(.medium))
                    .foregroundColor(primaryText)
            }

            HStack(spacing: 12) {
                metricBox(report.beforeMetric, bg: pillBg, fg: secondaryText)
                Image(systemName: "arrow.right")
                    .font(DS.body(.semibold))
                    .foregroundColor(secondaryText)
                metricBox(report.afterMetric, bg: accent.opacity(darkTheme ? 0.28 : 0.14), fg: primaryText)
            }

            Spacer(minLength: 0)

            HStack {
                Text(report.detailLine)
                    .font(DS.cap())
                    .foregroundColor(secondaryText)
                    .lineLimit(1)
                Spacer()
                Text("Native Swift · Zero Telemetry")
                    .font(DS.cap(.semibold))
                    .foregroundColor(secondaryText)
            }
        }
        .padding(24)
        .frame(width: 560, height: 320, alignment: .topLeading)
        .background(
            LinearGradient(colors: [bgTop, bgBot], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(darkTheme ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    private func metricBox(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(DS.sub(.semibold))
            .foregroundColor(fg)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DS.r.control, style: .continuous).fill(bg))
    }
}

@MainActor
enum ReportCardRenderer {
    static func renderImage(_ report: OptimizationReport, darkTheme: Bool = true) -> NSImage? {
        let renderer = ImageRenderer(content: OptimizationReportCardView(report: report, darkTheme: darkTheme))
        renderer.scale = 2.0
        return renderer.nsImage
    }

    @discardableResult
    static func copyToPasteboard(_ report: OptimizationReport, darkTheme: Bool = true) -> Bool {
        guard let img = renderImage(report, darkTheme: darkTheme),
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return false
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        ToastCenter.shared.show(L.text("优化战报图已复制到剪贴板，可直接粘贴分享", "Report card copied to clipboard"), symbol: "photo.on.rectangle.angled", tint: good)
        return true
    }
}
