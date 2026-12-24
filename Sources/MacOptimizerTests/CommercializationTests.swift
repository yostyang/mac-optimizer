// 商业化与合规改造单元测试（覆盖 P0-2 / P1-1 / P1-2 / P2-1 核心逻辑）
import Foundation

private final class MockLicenseKeychain: LicenseKeychainStore, @unchecked Sendable {
    var stored: LicenseRecord?
    func load() -> LicenseRecord? { stored }
    @discardableResult func save(_ record: LicenseRecord) -> Bool { stored = record; return true }
    @discardableResult func clear() -> Bool { stored = nil; return true }
}

private struct MockLicenseTransport: LicenseTransport {
    var activateResult: LicenseAPIResponse
    var validateResult: LicenseAPIResponse
    var failNetwork = false

    func activate(key: String, instanceName: String) async throws -> LicenseAPIResponse {
        if failNetwork { throw URLError(.notConnectedToInternet) }
        return activateResult
    }

    func validate(key: String, instanceID: String) async throws -> LicenseAPIResponse {
        if failNetwork { throw URLError(.notConnectedToInternet) }
        return validateResult
    }

    func deactivate(key: String, instanceID: String) async throws -> Bool {
        if failNetwork { throw URLError(.notConnectedToInternet) }
        return true
    }
}

@MainActor
enum CommercializationTests {
    static func tests() {
        MOTests.sec("商业化与合规改造（P0-2 / P1-1 / P1-2 / P2-1）")
        signingTests()
        licenseConfigAndRecordTests()
        growthAndReportTests()
    }

    private static func signingTests() {
        MOTests.check(ChargeConst.certLeaf == BuildSigning.certLeafSHA1, "ChargeConst.certLeaf 由 BuildSigning 编译期注入")
        MOTests.check(ChargeConst.certLeaf.count == 40, "默认签名指纹为 40 位 SHA-1", ChargeConst.certLeaf)

        let suite = "mo.test.signing.\(getpid())"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        defer { ud.removePersistentDomain(forName: suite) }
        MOTests.check(!HelperCheck.certChanged(defaults: ud, current: "aaaa"), "首次未记录证书时不误判变更")
        HelperCheck.recordCertLeaf("aaaa", defaults: ud)
        MOTests.check(!HelperCheck.certChanged(defaults: ud, current: "AAAA"), "同证书大小写不误判变更")
        MOTests.check(HelperCheck.certChanged(defaults: ud, current: "bbbb"), "切换到正式 Developer ID 证书时准确识别变更")
    }

    private static func licenseConfigAndRecordTests() {
        let cfg = LicenseConfig(
            storeID: 1001,
            singleProductID: 2001,
            suiteProductID: 2002,
            apiHost: "api.lemonsqueezy.com",
            purchaseURL: LicenseConfig.defaultPurchaseURL,
            offlineGraceDays: 14
        )
        MOTests.check(cfg.resolvePlan(storeID: 1001, productID: 2001, productName: "Mac Optimizer Pro") == .proSingle, "识别单品 Pro License")
        MOTests.check(cfg.resolvePlan(storeID: 1001, productID: 2002, productName: "Yost Suite") == .yostSuite, "识别 Yost Suite 全家桶 License")
        MOTests.check(cfg.resolvePlan(storeID: 9999, productID: 2001, productName: "Other") == nil, "非本商店 StoreID 拒绝激活")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sig = LicenseRecord.computeSignature(key: "PRO-1234-5678", instanceID: "inst-1", plan: .yostSuite, validatedAt: now)
        var rec = LicenseRecord(
            licenseKey: "PRO-1234-5678",
            instanceID: "inst-1",
            instanceName: "Yost-MBP",
            plan: .yostSuite,
            customerEmail: "user@example.com",
            activatedAt: now,
            lastValidatedAt: now,
            signature: sig
        )
        MOTests.check(rec.isSignatureValid, "LicenseRecord HMAC 签名有效")
        MOTests.check(rec.isWithinOfflineGrace(days: 14, now: now.addingTimeInterval(13 * 86_400)), "14 天离线宽限期内保持有效")
        MOTests.check(!rec.isWithinOfflineGrace(days: 14, now: now.addingTimeInterval(15 * 86_400)), "超过 14 天离线宽限期自动失效")
        rec.plan = .proSingle
        MOTests.check(!rec.isSignatureValid, "篡改 plan 字段后 HMAC 校验立即拒绝")

        let kc = MockLicenseKeychain()
        let okRes = LicenseAPIResponse(valid: true, error: nil, instanceID: "inst-1", storeID: 1001, productID: 2002, productName: "Yost Suite", customerEmail: "a@b.com")
        let mgr = LicenseManager(config: cfg, transport: MockLicenseTransport(activateResult: okRes, validateResult: okRes), keychain: kc)
        mgr.testingOverride = .free
        var ran = false
        let allowed = mgr.requirePro(.workScenes) { ran = true }
        MOTests.check(!allowed && !ran && mgr.showPaywall && mgr.paywallFeature == .workScenes, "Free 模式下触发 Pro 功能弹出温和升级窗")
        mgr.testingOverride = .yostSuite
        let allowedPro = mgr.requirePro(.workScenes) { ran = true }
        MOTests.check(allowedPro && ran, "Pro / 全家桶解锁后直接放行")
    }

    private static func growthAndReportTests() {
        MOTests.check(OnboardingScanner.classify("Cursor Helper") == L.text("AI / IDE", "AI / IDE"), "初检正确分类 AI IDE 进程")
        MOTests.check(OnboardingScanner.classify("Google Chrome") == L.text("浏览器", "Browser"), "初检正确分类浏览器进程")

        var snap = Snapshot()
        snap.chip = "Apple M3 Max"
        snap.osVersion = "macOS 15"
        snap.diskFreeGB = 128.5
        snap.memUsedGB = 24.0
        let rep = OptimizationReport.fromCleanup(freedBytes: 2_147_483_648, itemCount: 5, snapshot: snap)
        MOTests.check(rep.deviceLine.contains("Apple M3 Max") && !rep.headlineValue.isEmpty, "优化战报生成真实设备与释放空间数据", rep.headlineValue)

        let items = CmdIndex.actions("战报")
        MOTests.check(items.contains { $0.id == "action.shareReport" }, "全局命令搜索命中「生成优化战报图」")
    }
}
