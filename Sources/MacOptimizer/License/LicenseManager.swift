// 商业化 License 激活与 Free/Pro 权益控制（纯 URLSession + Security Keychain + CryptoKit，零第三方依赖）
import Foundation
import Security
import CryptoKit
import SwiftUI

enum LicensePlan: String, Codable, Equatable, Sendable {
    case free
    case proSingle
    case yostSuite

    var displayName: String {
        switch self {
        case .free: return L.text("免费版 (Free)", "Free")
        case .proSingle: return L.text("专业版 (Pro)", "Pro")
        case .yostSuite: return L.text("Yost Suite 全家桶", "Yost Suite")
        }
    }

    var isPro: Bool { self != .free }
}

enum ProFeature: String, CaseIterable, Identifiable, Sendable {
    case memoryLeakTracking
    case workScenes
    case deepCleanAndUninstall
    case chargeLimit
    case ddcDisplayControl

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .memoryLeakTracking: return "waveform.path.ecg"
        case .workScenes: return "sparkles.rectangle.stack"
        case .deepCleanAndUninstall: return "trash.slash"
        case .chargeLimit: return "battery.75"
        case .ddcDisplayControl: return "display"
        }
    }

    var title: String {
        switch self {
        case .memoryLeakTracking: return L.text("60 秒内存泄漏追踪与一键止血", "60s Memory Leak Tracking & One-Click Relief")
        case .workScenes: return L.text("一键工作场景切换", "One-Click Work Scenes")
        case .deepCleanAndUninstall: return L.text("深度开发 / AI 缓存清理与应用卸载", "Deep Dev/AI Cache Clean & App Uninstaller")
        case .chargeLimit: return L.text("电池充电上限硬件控制", "Hardware Battery Charge Limit")
        case .ddcDisplayControl: return L.text("外接显示器 DDC/CI 硬件控制", "External Display DDC/CI Hardware Control")
        }
    }

    var subtitle: String {
        switch self {
        case .memoryLeakTracking: return L.text("滑窗追踪 AI IDE 与浏览器持续增长进程并一键释放", "Track runaway AI IDE & browser memory growth and reclaim safely")
        case .workScenes: return L.text("带鱼屏、离电续航、会议静音场景一键切换并支持撤销", "Switch ultrawide, battery-saver, and meeting setups with instant undo")
        case .deepCleanAndUninstall: return L.text("安全移入废纸篓，彻底清理缓存与残留偏好文件", "Trash-first deep cleanup for Xcode, npm, AI models, and app leftovers")
        case .chargeLimit: return L.text("通过原生 SMC 保护电池健康，接外接屏自动避让", "Protect battery lifespan via native SMC with external-display safety")
        case .ddcDisplayControl: return L.text("免驱动直接调节外接显示器硬件亮度、对比度与色温", "Adjust external display hardware brightness and profiles natively")
        }
    }
}

struct LicenseConfig: Equatable, Sendable {
    let storeID: Int?
    let singleProductID: Int?
    let suiteProductID: Int?
    let apiHost: String
    let purchaseURL: URL
    let offlineGraceDays: Int

    static var defaultPurchaseURL: URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = "yostyang.github.io"
        c.path = "/mac-optimizer/"
        c.fragment = "pricing"
        return c.url!
    }

    static func load(bundle: Bundle = .main, env: [String: String] = ProcessInfo.processInfo.environment) -> LicenseConfig {
        func intVal(_ envKey: String, _ plistKey: String) -> Int? {
            if let s = env[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines), let v = Int(s), v > 0 { return v }
            if let v = bundle.object(forInfoDictionaryKey: plistKey) as? Int, v > 0 { return v }
            if let s = bundle.object(forInfoDictionaryKey: plistKey) as? String, let v = Int(s), v > 0 { return v }
            return nil
        }
        let host = env["MO_LICENSE_API_HOST"]
            ?? (bundle.object(forInfoDictionaryKey: "MOLicenseAPIHost") as? String)
            ?? "api.lemonsqueezy.com"
        let customPurchase = env["MO_PURCHASE_URL"]
            ?? (bundle.object(forInfoDictionaryKey: "MOPurchaseURL") as? String)
        let purchase = customPurchase.flatMap(URL.init(string:)) ?? defaultPurchaseURL
        return LicenseConfig(
            storeID: intVal("MO_LS_STORE_ID", "MOLemonSqueezyStoreID"),
            singleProductID: intVal("MO_LS_PRODUCT_ID", "MOLemonSqueezyProductID"),
            suiteProductID: intVal("MO_LS_SUITE_PRODUCT_ID", "MOLemonSqueezySuiteProductID"),
            apiHost: host,
            purchaseURL: purchase,
            offlineGraceDays: 14
        )
    }

    func resolvePlan(storeID: Int?, productID: Int?, productName: String?) -> LicensePlan? {
        if let expectedStore = self.storeID, let actualStore = storeID, actualStore != expectedStore {
            return nil
        }
        if let suiteID = self.suiteProductID, let actualProduct = productID, actualProduct == suiteID {
            return .yostSuite
        }
        if let singleID = self.singleProductID, let actualProduct = productID, actualProduct == singleID {
            return .proSingle
        }
        if let name = productName?.lowercased(), name.contains("suite") || name.contains("bundle") || name.contains("全家桶") {
            return .yostSuite
        }
        if self.singleProductID == nil && self.suiteProductID == nil {
            return .proSingle
        }
        return nil
    }
}

struct LicenseRecord: Codable, Equatable, Sendable {
    var licenseKey: String
    var instanceID: String
    var instanceName: String
    var plan: LicensePlan
    var customerEmail: String
    var activatedAt: Date
    var lastValidatedAt: Date
    var signature: String

    static func computeSignature(key: String, instanceID: String, plan: LicensePlan, validatedAt: Date) -> String {
        let secret = SymmetricKey(data: Data("com.yost.macoptimizer.license.v1|\(ChargeConst.appID)".utf8))
        let payload = "\(key)|\(instanceID)|\(plan.rawValue)|\(Int(validatedAt.timeIntervalSince1970))"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: secret)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    var isSignatureValid: Bool {
        signature == Self.computeSignature(key: licenseKey, instanceID: instanceID, plan: plan, validatedAt: lastValidatedAt)
    }

    func isWithinOfflineGrace(days: Int = 14, now: Date = Date()) -> Bool {
        guard isSignatureValid else { return false }
        let limit = TimeInterval(max(1, days) * 86_400)
        return now.timeIntervalSince(lastValidatedAt) <= limit
    }

    func maskedKey() -> String {
        let trimmed = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8 else { return "••••" }
        return "\(trimmed.prefix(4))••••\(trimmed.suffix(4))"
    }
}

struct LicenseAPIResponse: Equatable, Sendable {
    let valid: Bool
    let error: String?
    let instanceID: String?
    let storeID: Int?
    let productID: Int?
    let productName: String?
    let customerEmail: String?
}

protocol LicenseTransport: Sendable {
    func activate(key: String, instanceName: String) async throws -> LicenseAPIResponse
    func validate(key: String, instanceID: String) async throws -> LicenseAPIResponse
    func deactivate(key: String, instanceID: String) async throws -> Bool
}

struct LemonSqueezyTransport: LicenseTransport {
    let apiHost: String

    init(apiHost: String = "api.lemonsqueezy.com") {
        self.apiHost = apiHost
    }

    func endpointURL(_ action: String) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = apiHost
        c.path = "/v1/licenses/\(action)"
        return c.url!
    }

    func activate(key: String, instanceName: String) async throws -> LicenseAPIResponse {
        try await post(endpoint: "activate", params: ["license_key": key, "instance_name": instanceName])
    }

    func validate(key: String, instanceID: String) async throws -> LicenseAPIResponse {
        try await post(endpoint: "validate", params: ["license_key": key, "instance_id": instanceID])
    }

    func deactivate(key: String, instanceID: String) async throws -> Bool {
        let res = try await post(endpoint: "deactivate", params: ["license_key": key, "instance_id": instanceID])
        return res.valid
    }

    private func post(endpoint: String, params: [String: String]) async throws -> LicenseAPIResponse {
        var req = URLRequest(url: endpointURL(endpoint))
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = params.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        req.httpBody = Data(body.utf8)

        let (data, _) = try await URLSession.shared.data(for: req)
        return Self.parseResponse(data)
    }

    static func parseResponse(_ data: Data) -> LicenseAPIResponse {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return LicenseAPIResponse(valid: false, error: L.text("无法解析授权服务器响应", "Invalid response from license server"),
                                      instanceID: nil, storeID: nil, productID: nil, productName: nil, customerEmail: nil)
        }
        let activated = (obj["activated"] as? Bool) ?? false
        let valid = (obj["valid"] as? Bool) ?? false
        let deactivated = (obj["deactivated"] as? Bool) ?? false
        let ok = activated || valid || deactivated
        let error = obj["error"] as? String
        let instance = obj["instance"] as? [String: Any]
        let meta = obj["meta"] as? [String: Any]
        return LicenseAPIResponse(
            valid: ok,
            error: error,
            instanceID: instance?["id"] as? String,
            storeID: meta?["store_id"] as? Int,
            productID: meta?["product_id"] as? Int,
            productName: meta?["product_name"] as? String,
            customerEmail: meta?["customer_email"] as? String
        )
    }
}

protocol LicenseKeychainStore: Sendable {
    func load() -> LicenseRecord?
    @discardableResult func save(_ record: LicenseRecord) -> Bool
    @discardableResult func clear() -> Bool
}

struct SystemLicenseKeychain: LicenseKeychainStore {
    let service: String
    let account: String

    init(service: String = "com.yost.macoptimizer.license", account: String = "active_license") {
        self.service = service
        self.account = account
    }

    func load() -> LicenseRecord? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let rec = try? JSONDecoder().decode(LicenseRecord.self, from: data),
              rec.isSignatureValid else {
            return nil
        }
        return rec
    }

    @discardableResult
    func save(_ record: LicenseRecord) -> Bool {
        guard let data = try? JSONEncoder().encode(record) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func clear() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

@MainActor
final class LicenseManager: ObservableObject {
    static let shared = LicenseManager()

    #if DEV_UNLOCK_PRO || MO_TESTS
    static let buildUnlocked = true
    #else
    static let buildUnlocked = false
    #endif

    @Published private(set) var record: LicenseRecord?
    @Published private(set) var busy = false
    @Published var statusNote = ""
    @Published var statusKind: StateKind = .empty
    @Published var showPaywall = false
    @Published var paywallFeature: ProFeature?

    /// 测试或开发期覆盖开关（nil 表示按真实 Keychain + 编译宏判断）
    var testingOverride: LicensePlan?
    var now: () -> Date = Date.init
    let config: LicenseConfig
    private let transport: LicenseTransport
    private let keychain: LicenseKeychainStore

    init(
        config: LicenseConfig = .load(),
        transport: LicenseTransport? = nil,
        keychain: LicenseKeychainStore = SystemLicenseKeychain()
    ) {
        self.config = config
        self.transport = transport ?? LemonSqueezyTransport(apiHost: config.apiHost)
        self.keychain = keychain
        self.record = keychain.load()
    }

    var activePlan: LicensePlan {
        if let override = testingOverride { return override }
        if let rec = record, rec.isWithinOfflineGrace(days: config.offlineGraceDays, now: now()) {
            return rec.plan
        }
        if Self.buildUnlocked { return .proSingle }
        return .free
    }

    var isProUnlocked: Bool { activePlan.isPro }

    var offlineGraceRemainingDays: Int? {
        guard let rec = record, rec.isSignatureValid else { return nil }
        let elapsed = max(0, now().timeIntervalSince(rec.lastValidatedAt))
        let total = TimeInterval(config.offlineGraceDays * 86_400)
        return max(0, Int(ceil((total - elapsed) / 86_400)))
    }

    func canUse(_ feature: ProFeature) -> Bool {
        isProUnlocked
    }

    /// 温和付费墙入口：已解锁直接执行；未解锁弹出升级对比与激活弹窗
    @discardableResult
    func requirePro(_ feature: ProFeature, action: () -> Void) -> Bool {
        if canUse(feature) {
            action()
            return true
        }
        paywallFeature = feature
        showPaywall = true
        return false
    }

    func openPaywall(for feature: ProFeature? = nil) {
        paywallFeature = feature
        showPaywall = true
    }

    func activate(rawKey: String) async -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            statusKind = .failed
            statusNote = L.text("请输入激活码", "Please enter a license key")
            return false
        }
        busy = true
        statusKind = .loading
        statusNote = L.text("正在连接授权服务器验证激活码…", "Activating license…")
        defer { busy = false }

        let hostName = Host.current().localizedName ?? "Mac"
        do {
            let res = try await transport.activate(key: key, instanceName: hostName)
            guard res.valid else {
                statusKind = .failed
                statusNote = res.error ?? L.text("激活码无效或已达到设备上限", "Invalid license key or activation limit reached")
                return false
            }
            guard let plan = config.resolvePlan(storeID: res.storeID, productID: res.productID, productName: res.productName) else {
                statusKind = .failed
                statusNote = L.text("该激活码不适用于 Mac 一键优化", "This license key is not valid for Mac Optimizer")
                return false
            }
            let ts = now()
            let instanceID = res.instanceID ?? UUID().uuidString
            let sig = LicenseRecord.computeSignature(key: key, instanceID: instanceID, plan: plan, validatedAt: ts)
            let rec = LicenseRecord(
                licenseKey: key,
                instanceID: instanceID,
                instanceName: hostName,
                plan: plan,
                customerEmail: res.customerEmail ?? "",
                activatedAt: ts,
                lastValidatedAt: ts,
                signature: sig
            )
            keychain.save(rec)
            record = rec
            statusKind = .done
            statusNote = L.text("已激活 \(plan.displayName)", "Activated \(plan.displayName)")
            ToastCenter.shared.show(L.text("已解锁 \(plan.displayName)", "\(plan.displayName) unlocked"), symbol: "checkmark.seal.fill", tint: good)
            return true
        } catch {
            statusKind = .failed
            statusNote = L.text("网络请求失败，请检查网络连接后重试", "Network error. Please check your connection and try again.")
            return false
        }
    }

    /// 静默在线续验：每 24 小时校验一次；断网时不弹窗打断，继续走 14 天离线宽限期
    func validateIfNeeded(force: Bool = false) async {
        guard let rec = record, rec.isSignatureValid else { return }
        if !force, now().timeIntervalSince(rec.lastValidatedAt) < 86_400 { return }
        if force {
            busy = true
            statusKind = .loading
            statusNote = L.text("正在刷新授权状态…", "Validating license…")
        }
        defer { if force { busy = false } }

        do {
            let res = try await transport.validate(key: rec.licenseKey, instanceID: rec.instanceID)
            if res.valid {
                let ts = now()
                let updatedPlan = config.resolvePlan(storeID: res.storeID, productID: res.productID, productName: res.productName) ?? rec.plan
                let sig = LicenseRecord.computeSignature(key: rec.licenseKey, instanceID: rec.instanceID, plan: updatedPlan, validatedAt: ts)
                let updated = LicenseRecord(
                    licenseKey: rec.licenseKey,
                    instanceID: rec.instanceID,
                    instanceName: rec.instanceName,
                    plan: updatedPlan,
                    customerEmail: res.customerEmail ?? rec.customerEmail,
                    activatedAt: rec.activatedAt,
                    lastValidatedAt: ts,
                    signature: sig
                )
                keychain.save(updated)
                record = updated
                if force {
                    statusKind = .done
                    statusNote = L.text("授权状态有效（离线宽限已刷新至 \(config.offlineGraceDays) 天）", "License valid (14-day offline grace refreshed)")
                }
            } else {
                keychain.clear()
                record = nil
                statusKind = .failed
                statusNote = res.error ?? L.text("授权已失效或已在其他设备解绑", "License is no longer valid")
            }
        } catch {
            // 断网或超时：静默保留 14 天离线宽限期，不打断用户
            if force {
                statusKind = .empty
                let left = offlineGraceRemainingDays ?? 0
                statusNote = L.text("当前离线，已自动启用离线宽限（剩余 \(left) 天）", "Offline mode active (\(left) days grace remaining)")
            }
        }
    }

    func deactivate() async {
        guard let rec = record else { return }
        busy = true
        statusKind = .loading
        statusNote = L.text("正在解绑当前设备…", "Deactivating this Mac…")
        defer { busy = false }

        _ = try? await transport.deactivate(key: rec.licenseKey, instanceID: rec.instanceID)
        keychain.clear()
        record = nil
        statusKind = .done
        statusNote = L.text("已解绑本机授权，可在其他 Mac 上重新激活", "Deactivated on this Mac. You can activate on another Mac.")
    }
}
