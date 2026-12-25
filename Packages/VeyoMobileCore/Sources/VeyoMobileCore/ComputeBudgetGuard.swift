import Foundation

/// Normalized thermal tier decoupled from Foundation's `ProcessInfo.ThermalState` for cross-platform & unit-test clarity.
public enum ComputeThermalLevel: Int, Codable, Equatable, Hashable, Comparable, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public static func < (lhs: ComputeThermalLevel, rhs: ComputeThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(processInfoState: ProcessInfo.ThermalState) {
        switch processInfoState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .fair
        }
    }

    public var displayTitle: String {
        switch self {
        case .nominal: return "正常"
        case .fair: return "微热"
        case .serious: return "发热（限频）"
        case .critical: return "严重过热"
        }
    }
}

/// Real-time device telemetry inputs fed into `ComputeBudgetEvaluator`.
public struct ComputeTelemetryInput: Equatable, Hashable, Sendable {
    public var isLowPowerModeEnabled: Bool
    public var thermalLevel: ComputeThermalLevel
    public var isUnderMemoryPressure: Bool
    public var isInteractiveBusy: Bool
    public var isChargingOrPluggedIn: Bool
    /// Recent measured UI FPS (`nil` if FPS probe is idle).
    public var measuredFPS: Double?
    /// Continuous duration (seconds) where FPS remained below smooth threshold.
    public var sustainedLagSeconds: Double
    /// Physical RAM in gigabytes (used to detect lower-spec devices).
    public var physicalMemoryGB: Double

    public init(
        isLowPowerModeEnabled: Bool = false,
        thermalLevel: ComputeThermalLevel = .nominal,
        isUnderMemoryPressure: Bool = false,
        isInteractiveBusy: Bool = false,
        isChargingOrPluggedIn: Bool = false,
        measuredFPS: Double? = nil,
        sustainedLagSeconds: Double = 0,
        physicalMemoryGB: Double = 6.0
    ) {
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.thermalLevel = thermalLevel
        self.isUnderMemoryPressure = isUnderMemoryPressure
        self.isInteractiveBusy = isInteractiveBusy
        self.isChargingOrPluggedIn = isChargingOrPluggedIn
        self.measuredFPS = measuredFPS
        self.sustainedLagSeconds = max(0, sustainedLagSeconds)
        self.physicalMemoryGB = max(1.0, physicalMemoryGB)
    }
}

/// Actionable decision produced by `ComputeBudgetEvaluator`.
public enum ComputeGuardStatus: Equatable, Hashable, Sendable {
    case ready
    case deferredUntilIdle
    case pausedLowPowerMode
    case pausedThermal(ComputeThermalLevel)
    case pausedMemoryPressure
    case lagWarningSuggested(fps: Double)
    case autoDisabledSevereLag(fps: Double)

    public var isAllowedForRealtimeAnalysis: Bool {
        switch self {
        case .ready, .lagWarningSuggested:
            return true
        case .deferredUntilIdle, .pausedLowPowerMode, .pausedThermal, .pausedMemoryPressure, .autoDisabledSevereLag:
            return false
        }
    }

    public var isAllowedForBackgroundTraining: Bool {
        switch self {
        case .ready:
            return true
        case .deferredUntilIdle, .pausedLowPowerMode, .pausedThermal, .pausedMemoryPressure, .lagWarningSuggested, .autoDisabledSevereLag:
            return false
        }
    }

    public var shouldPromptUserToDisableAI: Bool {
        if case .lagWarningSuggested = self { return true }
        return false
    }

    public var shouldAutoDisableAI: Bool {
        if case .autoDisabledSevereLag = self { return true }
        return false
    }

    public var shortBadgeTitle: String {
        switch self {
        case .ready:
            return "算力充沛"
        case .deferredUntilIdle:
            return "空闲时运行"
        case .pausedLowPowerMode:
            return "省电模式已暂停"
        case .pausedThermal(let level):
            return "机身\(level.displayTitle)·已暂停"
        case .pausedMemoryPressure:
            return "内存紧张·已暂停"
        case .lagWarningSuggested(let fps):
            return "检测到掉帧 (\(Int(fps.rounded()))fps)"
        case .autoDisabledSevereLag(let fps):
            return "严重卡顿 (\(Int(fps.rounded()))fps)·已熔断"
        }
    }

    public var detailMessage: String {
        switch self {
        case .ready:
            return "设备性能与电量状态良好，可安全执行本地 AI 分析与个性化训练。"
        case .deferredUntilIdle:
            return "当前正在流畅修图/播放或设备为轻量配置，AI 训练已自动延后至空闲或充电时执行。"
        case .pausedLowPowerMode:
            return "检测到系统已开启省电模式，已自动暂停所有端侧 AI 训练与后台分析。"
        case .pausedThermal:
            return "检测到机身温度偏高，为保障修图流畅度与电池健康，AI 训练与分析已自动暂停。"
        case .pausedMemoryPressure:
            return "当前可用内存紧张，已自动挂起端侧 AI 任务以优先保障修图渲染稳定。"
        case .lagWarningSuggested(let fps):
            return "检测到界面帧率降至约 \(Int(fps.rounded())) fps，建议暂时关闭本地 AI 分析以恢复丝滑体验。"
        case .autoDisabledSevereLag(let fps):
            return "检测到持续严重卡顿（约 \(Int(fps.rounded())) fps），已自动关闭本地 AI 分析与训练功能，你可随时在设置中重新开启。"
        }
    }
}

/// Complete snapshot exposed to Settings UI, Develop banners, and background AI schedulers.
public struct ComputeBudgetSnapshot: Equatable, Hashable, Sendable {
    public let status: ComputeGuardStatus
    public let telemetry: ComputeTelemetryInput
    public let recommendedModelTierHint: String

    public init(
        status: ComputeGuardStatus,
        telemetry: ComputeTelemetryInput,
        recommendedModelTierHint: String
    ) {
        self.status = status
        self.telemetry = telemetry
        self.recommendedModelTierHint = recommendedModelTierHint
    }

    public var isAllowedForRealtimeAnalysis: Bool { status.isAllowedForRealtimeAnalysis }
    public var isAllowedForBackgroundTraining: Bool { status.isAllowedForBackgroundTraining }
}

/// Pure, deterministic evaluator for Veyo's on-device AI performance & battery protection guard.
public enum ComputeBudgetEvaluator {
    /// FPS below this threshold for `warningLagDurationSeconds` raises a user suggestion.
    public static let warningFPSThreshold: Double = 36.0
    public static let warningLagDurationSeconds: Double = 2.5

    /// FPS below this threshold for `severeLagDurationSeconds` triggers automatic circuit-breaker shutdown.
    public static let severeFPSThreshold: Double = 22.0
    public static let severeLagDurationSeconds: Double = 3.5

    public static func evaluate(
        telemetry: ComputeTelemetryInput,
        settings: AIComputeProtectionSettings
    ) -> ComputeBudgetSnapshot {
        let tierHint = recommendedModelTier(physicalMemoryGB: telemetry.physicalMemoryGB)

        // 1. Low Power Mode hard stop
        if settings.autoPauseInLowPowerMode && telemetry.isLowPowerModeEnabled {
            return ComputeBudgetSnapshot(
                status: .pausedLowPowerMode,
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }

        // 2. Thermal throttle hard stop
        if settings.autoPauseOnThermalThrottle && telemetry.thermalLevel >= .serious {
            return ComputeBudgetSnapshot(
                status: .pausedThermal(telemetry.thermalLevel),
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }

        // 3. Memory pressure hard stop
        if telemetry.isUnderMemoryPressure {
            return ComputeBudgetSnapshot(
                status: .pausedMemoryPressure,
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }

        // 4. Severe sustained lag -> automatic circuit breaker
        if settings.autoDisableOnSevereLag,
           let fps = telemetry.measuredFPS,
           fps <= severeFPSThreshold,
           telemetry.sustainedLagSeconds >= severeLagDurationSeconds {
            return ComputeBudgetSnapshot(
                status: .autoDisabledSevereLag(fps: fps),
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }

        // 5. Moderate sustained lag -> advise user to disable AI analysis
        if settings.autoDisableOnSevereLag,
           let fps = telemetry.measuredFPS,
           fps <= warningFPSThreshold,
           telemetry.sustainedLagSeconds >= warningLagDurationSeconds {
            return ComputeBudgetSnapshot(
                status: .lagWarningSuggested(fps: fps),
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }

        // 6. Interactive busy or low-spec device deferral
        let isLowSpecDevice = telemetry.physicalMemoryGB < 5.0
        if telemetry.isInteractiveBusy {
            return ComputeBudgetSnapshot(
                status: .deferredUntilIdle,
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }
        if settings.preferIdleOrChargingForTraining && isLowSpecDevice && !telemetry.isChargingOrPluggedIn {
            return ComputeBudgetSnapshot(
                status: .deferredUntilIdle,
                telemetry: telemetry,
                recommendedModelTierHint: tierHint
            )
        }

        return ComputeBudgetSnapshot(
            status: .ready,
            telemetry: telemetry,
            recommendedModelTierHint: tierHint
        )
    }

    public static func recommendedModelTier(physicalMemoryGB: Double) -> String {
        if physicalMemoryGB >= 7.5 {
            return "Large（精细档 · 8GB+ 机型推荐）"
        } else if physicalMemoryGB >= 5.5 {
            return "Medium（均衡档 · 6GB 机型推荐）"
        } else {
            return "Small（轻量档 · 4GB 机型推荐）"
        }
    }
}
