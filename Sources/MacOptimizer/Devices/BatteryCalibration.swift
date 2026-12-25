import Foundation

// MARK: - P0：零改特权助手的「一键满充校准」状态机
struct CalibrationState: Codable, Equatable {
    enum Phase: String, Codable, Equatable {
        case idle
        case charging
        case soaking
        case pausedUnplugged
    }

    var phase: Phase = .idle
    var savedLimit: Int = 80
    var savedEnabled: Bool = true
    var soakMinutes: Int = 90
    var startedAt: Double? = nil
    var soakStartedAt: Double? = nil
    var beforeFullMah: Int = 0
    var beforeNominalMah: Int = 0
    var beforeHealth: Int? = nil

    var isActive: Bool { phase != .idle }

    func remainingSoakMinutes(now: Date = Date()) -> Int? {
        guard phase == .soaking, let start = soakStartedAt else { return nil }
        let totalSec = Double(soakMinutes * 60)
        let leftSec = max(0, totalSec - (now.timeIntervalSince1970 - start))
        return Int(ceil(leftSec / 60.0))
    }
}

struct CalibrationResult: Codable, Equatable {
    let completedAt: Double
    let beforeFullMah: Int
    let afterFullMah: Int
    let beforeHealth: Int?
    let afterHealth: Int?

    var deltaMah: Int { afterFullMah - beforeFullMah }

    var summaryText: String {
        if beforeFullMah > 0 && afterFullMah > 0 {
            let sign = deltaMah >= 0 ? "+" : ""
            return "上次校准：实测容量 \(beforeFullMah) → \(afterFullMah) mAh（\(sign)\(deltaMah) mAh）"
        }
        if let bh = beforeHealth, let ah = afterHealth {
            return "上次校准：健康度 \(bh)% → \(ah)%"
        }
        return "已完成一次满充校准并恢复充电上限"
    }
}

enum CalibrationAction: Equatable {
    case none
    case completed(CalibrationResult)
}

/// 纯逻辑校准状态推进器：无副作用，便于单元测试与重启恢复
enum CalibrationEngine {
    static func start(
        currentLimit: Int,
        currentEnabled: Bool,
        soakMinutes: Int = 90,
        snapshot s: Snapshot,
        now: Date = Date()
    ) -> CalibrationState {
        let clampedSoak = max(30, min(180, soakMinutes))
        let alreadyFull = (s.battery ?? 0) >= 100 || s.batteryFullyCharged
        let initialPhase: CalibrationState.Phase
        let soakStart: Double?
        if !s.onAC {
            initialPhase = .pausedUnplugged
            soakStart = nil
        } else if alreadyFull {
            initialPhase = .soaking
            soakStart = now.timeIntervalSince1970
        } else {
            initialPhase = .charging
            soakStart = nil
        }
        return CalibrationState(
            phase: initialPhase,
            savedLimit: currentLimit,
            savedEnabled: currentEnabled,
            soakMinutes: clampedSoak,
            startedAt: now.timeIntervalSince1970,
            soakStartedAt: soakStart,
            beforeFullMah: s.fullMah,
            beforeNominalMah: s.nominalMah,
            beforeHealth: s.batteryHealth
        )
    }

    static func tick(state: inout CalibrationState, snapshot s: Snapshot, now: Date = Date()) -> CalibrationAction {
        guard state.isActive else { return .none }
        let level = s.battery ?? 0
        let isFull = level >= 100 || s.batteryFullyCharged

        switch state.phase {
        case .idle:
            return .none
        case .charging:
            if !s.onAC {
                state.phase = .pausedUnplugged
                return .none
            }
            if isFull {
                state.phase = .soaking
                state.soakStartedAt = now.timeIntervalSince1970
            }
            return .none
        case .pausedUnplugged:
            if s.onAC {
                if state.soakStartedAt != nil && level >= 99 {
                    state.phase = .soaking
                } else if isFull {
                    state.phase = .soaking
                    state.soakStartedAt = now.timeIntervalSince1970
                } else {
                    state.phase = .charging
                }
            }
            return .none
        case .soaking:
            if !s.onAC {
                state.phase = .pausedUnplugged
                return .none
            }
            let start = state.soakStartedAt ?? now.timeIntervalSince1970
            state.soakStartedAt = start
            let elapsed = now.timeIntervalSince1970 - start
            if elapsed >= Double(state.soakMinutes * 60) {
                let res = CalibrationResult(
                    completedAt: now.timeIntervalSince1970,
                    beforeFullMah: state.beforeFullMah,
                    afterFullMah: s.fullMah,
                    beforeHealth: state.beforeHealth,
                    afterHealth: s.batteryHealth
                )
                state.phase = .idle
                state.startedAt = nil
                state.soakStartedAt = nil
                return .completed(res)
            }
            return .none
        }
    }
}

@MainActor
final class BatteryCalibration: ObservableObject {
    static let shared = BatteryCalibration()
    static let stateKey = "battery.calibration.state"
    static let resultKey = "battery.calibration.lastResult"

    let defaults: UserDefaults
    @Published private(set) var state: CalibrationState
    @Published private(set) var lastResult: CalibrationResult?

    var isActive: Bool { state.isActive }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.stateKey),
           let s = try? JSONDecoder().decode(CalibrationState.self, from: d) {
            self.state = s
        } else {
            self.state = CalibrationState()
        }
        if let d = defaults.data(forKey: Self.resultKey),
           let r = try? JSONDecoder().decode(CalibrationResult.self, from: d) {
            self.lastResult = r
        } else {
            self.lastResult = nil
        }
    }

    func start(
        soakMinutes: Int = 90,
        chargeClient: ChargeClient = .shared,
        snapshot: Snapshot = Monitor.shared.s,
        now: Date = Date()
    ) {
        let prevLimit = chargeClient.st.settings.limit
        let prevEnabled = chargeClient.st.settings.enabled
        state = CalibrationEngine.start(
            currentLimit: prevLimit,
            currentEnabled: prevEnabled,
            soakMinutes: soakMinutes,
            snapshot: snapshot,
            now: now
        )
        persist()
        if prevEnabled {
            chargeClient.setLimit(prevLimit, enabled: false)
        }
    }

    func cancel(chargeClient: ChargeClient = .shared) {
        let savedLimit = state.savedLimit
        let savedEnabled = state.savedEnabled
        state.phase = .idle
        state.startedAt = nil
        state.soakStartedAt = nil
        persist()
        if chargeClient.phase == .ready {
            chargeClient.setLimit(savedLimit, enabled: savedEnabled)
        }
    }

    func handle(
        _ snapshot: Snapshot,
        chargeClient: ChargeClient = .shared,
        history: BatteryHistory = .shared,
        alerts: BatteryAlerts = .shared,
        now: Date = Date()
    ) {
        guard state.isActive else { return }
        let savedLimit = state.savedLimit
        let savedEnabled = state.savedEnabled
        var next = state
        let action = CalibrationEngine.tick(state: &next, snapshot: snapshot, now: now)
        if next != state {
            state = next
            persist()
        }
        if case .completed(let result) = action {
            lastResult = result
            persist()
            if chargeClient.phase == .ready {
                chargeClient.setLimit(savedLimit, enabled: savedEnabled)
            }
            history.markCalibrated(at: now)
            alerts.fireCalibrationDone(result)
        }
    }

    func statusLine(now: Date = Date()) -> String {
        switch state.phase {
        case .idle:
            return ""
        case .charging:
            return "满充校准中：正在充至 100%，充满后将静置 \(state.soakMinutes) 分钟并自动恢复 \(state.savedLimit)% 上限"
        case .soaking:
            let left = state.remainingSoakMinutes(now: now) ?? state.soakMinutes
            return "满充校准中：已满电静置，剩余约 \(left) 分钟后自动恢复 \(state.savedLimit)% 上限"
        case .pausedUnplugged:
            return "满充校准已暂停：请接通电源继续，或取消校准并恢复 \(state.savedLimit)% 上限"
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(state) { defaults.set(d, forKey: Self.stateKey) }
        if let r = lastResult, let d = try? JSONEncoder().encode(r) { defaults.set(d, forKey: Self.resultKey) }
    }
}
