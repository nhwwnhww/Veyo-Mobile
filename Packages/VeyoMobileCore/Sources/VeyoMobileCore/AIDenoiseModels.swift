import Foundation

/// Execution backend for Veyo's Photo & Video AI Denoise engines.
/// `.adaptiveGPU` runs immediately with zero bundled model weights (CoreImage/Metal edge-preserving + temporal).
/// `.coreML` delegates to a registered CoreML `.mlpackage` provider when installed, falling back seamlessly to `.adaptiveGPU`.
public enum AIDenoiseEngineMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case adaptiveGPU
    case coreML

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .adaptiveGPU: return "GPU 自适应"
        case .coreML: return "CoreML 模型"
        }
    }

    public var shortBadge: String {
        switch self {
        case .adaptiveGPU: return "GPU"
        case .coreML: return "CoreML"
        }
    }
}

/// Availability status of an optional plug-in CoreML denoise model slot.
public enum AIDenoiseCoreMLSlotStatus: Equatable, Hashable, Sendable {
    case unconfigured
    case ready(modelName: String, version: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var badgeText: String {
        switch self {
        case .unconfigured:
            return "CoreML 槽位就绪（未载入）"
        case .ready(let modelName, let version):
            return "\(modelName) v\(version)"
        }
    }

    public var detailText: String {
        switch self {
        case .unconfigured:
            return "当前使用端侧 GPU 自适应 AI 降噪；后续放入 .mlpackage 并注册即可无感切换。"
        case .ready(let modelName, let version):
            return "已载入端侧神经网络模型 \(modelName) (\(version))。"
        }
    }
}

/// Adjustable parameter descriptors for Photo AI Denoise UI sliders.
public enum PhotoAIDenoiseParameter: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case strength
    case colorStrength
    case detailPreservation
    case shadowBoost

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .strength: return "亮度降噪"
        case .colorStrength: return "彩噪抑制"
        case .detailPreservation: return "细节保留"
        case .shadowBoost: return "暗部加强"
        }
    }

    public var systemImage: String {
        switch self {
        case .strength: return "sparkles"
        case .colorStrength: return "paintpalette"
        case .detailPreservation: return "viewfinder"
        case .shadowBoost: return "moon.stars"
        }
    }

    public var range: ClosedRange<Double> { 0.0...100.0 }
    public var step: Double { 1.0 }

    public var defaultValue: Double {
        switch self {
        case .strength: return 0.0
        case .colorStrength: return 45.0
        case .detailPreservation: return 65.0
        case .shadowBoost: return 55.0
        }
    }

    public func formattedValue(_ value: Double) -> String {
        "\(Int(value.rounded()))"
    }
}

/// Non-destructive Photo AI Denoise settings persisted in project JSON and synced via `.veyopack`.
public struct PhotoAIDenoiseSettings: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    /// Primary luma noise reduction intensity (`0...100`).
    public var strength: Double
    /// Chroma / color blotch suppression intensity (`0...100`, default `45`).
    public var colorStrength: Double
    /// Edge & micro-detail preservation (`0...100`, default `65`).
    public var detailPreservation: Double
    /// Extra adaptive denoise weight in deep shadows (`0...100`, default `55`).
    public var shadowBoost: Double
    /// Preferred execution engine (`.adaptiveGPU` active by default; `.coreML` reserved plugin slot).
    public var engineMode: AIDenoiseEngineMode

    public static let `default` = PhotoAIDenoiseSettings()

    public init(
        isEnabled: Bool = false,
        strength: Double = 0.0,
        colorStrength: Double = 45.0,
        detailPreservation: Double = 65.0,
        shadowBoost: Double = 55.0,
        engineMode: AIDenoiseEngineMode = .adaptiveGPU
    ) {
        self.isEnabled = isEnabled
        self.strength = Self.clamp(strength)
        self.colorStrength = Self.clamp(colorStrength)
        self.detailPreservation = Self.clamp(detailPreservation)
        self.shadowBoost = Self.clamp(shadowBoost)
        self.engineMode = engineMode
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case strength
        case colorStrength
        case detailPreservation
        case shadowBoost
        case engineMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.strength = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .strength) ?? 0.0)
        self.colorStrength = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .colorStrength) ?? 45.0)
        self.detailPreservation = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .detailPreservation) ?? 65.0)
        self.shadowBoost = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .shadowBoost) ?? 55.0)
        self.engineMode = try container.decodeIfPresent(AIDenoiseEngineMode.self, forKey: .engineMode) ?? .adaptiveGPU
    }

    public var hasActiveEffect: Bool {
        isEnabled && (strength > 0.5 || colorStrength > 0.5)
    }

    public var isDefault: Bool {
        !hasActiveEffect
    }

    public func value(for parameter: PhotoAIDenoiseParameter) -> Double {
        switch parameter {
        case .strength: return strength
        case .colorStrength: return colorStrength
        case .detailPreservation: return detailPreservation
        case .shadowBoost: return shadowBoost
        }
    }

    public mutating func setValue(_ value: Double, for parameter: PhotoAIDenoiseParameter) {
        let clamped = Self.clamp(value)
        switch parameter {
        case .strength:
            strength = clamped
            if clamped > 0.5 { isEnabled = true }
        case .colorStrength:
            colorStrength = clamped
        case .detailPreservation:
            detailPreservation = clamped
        case .shadowBoost:
            shadowBoost = clamped
        }
    }

    public mutating func reset() {
        self = .default
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, 0.0), 100.0)
    }
}

/// On-device noise analysis result for a still photo.
public struct PhotoNoiseAnalysis: Equatable, Hashable, Sendable {
    /// Normalized luminance noise score (`0...100`).
    public let lumaNoiseScore: Double
    /// Normalized chroma blotch noise score (`0...100`).
    public let chromaNoiseScore: Double
    /// Fraction of noise concentrated in shadow tones (`0...1`).
    public let shadowNoiseRatio: Double
    /// Human-readable severity classification (e.g. `"低噪点"`, `"中等噪点"`, `"高感噪点"`).
    public let severityLabel: String
    /// Suggested starting settings computed by the estimator.
    public let recommended: PhotoAIDenoiseSettings

    public init(
        lumaNoiseScore: Double,
        chromaNoiseScore: Double,
        shadowNoiseRatio: Double,
        severityLabel: String,
        recommended: PhotoAIDenoiseSettings
    ) {
        self.lumaNoiseScore = min(max(lumaNoiseScore, 0.0), 100.0)
        self.chromaNoiseScore = min(max(chromaNoiseScore, 0.0), 100.0)
        self.shadowNoiseRatio = min(max(shadowNoiseRatio, 0.0), 1.0)
        self.severityLabel = severityLabel
        self.recommended = recommended
    }
}

/// Adjustable parameter descriptors for Video AI Denoise UI sliders.
public enum VideoAIDenoiseParameter: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case strength
    case temporalStrength
    case chromaStrength
    case detailPreservation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .strength: return "空域降噪"
        case .temporalStrength: return "时域防闪烁"
        case .chromaStrength: return "彩噪抑制"
        case .detailPreservation: return "细节保留"
        }
    }

    public var systemImage: String {
        switch self {
        case .strength: return "sparkles"
        case .temporalStrength: return "film.stack"
        case .chromaStrength: return "paintpalette"
        case .detailPreservation: return "viewfinder"
        }
    }

    public var range: ClosedRange<Double> { 0.0...100.0 }
    public var step: Double { 1.0 }

    public var defaultValue: Double {
        switch self {
        case .strength: return 0.0
        case .temporalStrength: return 50.0
        case .chromaStrength: return 50.0
        case .detailPreservation: return 65.0
        }
    }

    public func formattedValue(_ value: Double) -> String {
        "\(Int(value.rounded()))"
    }
}

/// Non-destructive Video AI Denoise settings (real-time GPU spatial + temporal anti-flicker).
public struct VideoDenoiseSettings: Codable, Equatable, Hashable, Sendable {
    public var isEnabled: Bool
    /// Spatial edge-preserving luma denoise intensity (`0...100`).
    public var strength: Double
    /// Motion-adaptive temporal anti-flicker blending (`0...100`, default `50`).
    public var temporalStrength: Double
    /// YCbCr chroma noise suppression (`0...100`, default `50`).
    public var chromaStrength: Double
    /// Edge & texture preservation threshold (`0...100`, default `65`).
    public var detailPreservation: Double
    /// Preferred execution engine (`.adaptiveGPU` active by default; `.coreML` reserved plugin slot).
    public var engineMode: AIDenoiseEngineMode

    public static let `default` = VideoDenoiseSettings()

    public init(
        isEnabled: Bool = false,
        strength: Double = 0.0,
        temporalStrength: Double = 50.0,
        chromaStrength: Double = 50.0,
        detailPreservation: Double = 65.0,
        engineMode: AIDenoiseEngineMode = .adaptiveGPU
    ) {
        self.isEnabled = isEnabled
        self.strength = Self.clamp(strength)
        self.temporalStrength = Self.clamp(temporalStrength)
        self.chromaStrength = Self.clamp(chromaStrength)
        self.detailPreservation = Self.clamp(detailPreservation)
        self.engineMode = engineMode
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case strength
        case temporalStrength
        case chromaStrength
        case detailPreservation
        case engineMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.strength = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .strength) ?? 0.0)
        self.temporalStrength = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .temporalStrength) ?? 50.0)
        self.chromaStrength = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .chromaStrength) ?? 50.0)
        self.detailPreservation = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .detailPreservation) ?? 65.0)
        self.engineMode = try container.decodeIfPresent(AIDenoiseEngineMode.self, forKey: .engineMode) ?? .adaptiveGPU
    }

    public var hasActiveEffect: Bool {
        isEnabled && (strength > 0.5 || temporalStrength > 0.5 || chromaStrength > 0.5)
    }

    public var isDefault: Bool {
        !hasActiveEffect
    }

    public func value(for parameter: VideoAIDenoiseParameter) -> Double {
        switch parameter {
        case .strength: return strength
        case .temporalStrength: return temporalStrength
        case .chromaStrength: return chromaStrength
        case .detailPreservation: return detailPreservation
        }
    }

    public mutating func setValue(_ value: Double, for parameter: VideoAIDenoiseParameter) {
        let clamped = Self.clamp(value)
        switch parameter {
        case .strength:
            strength = clamped
            if clamped > 0.5 { isEnabled = true }
        case .temporalStrength:
            temporalStrength = clamped
        case .chromaStrength:
            chromaStrength = clamped
        case .detailPreservation:
            detailPreservation = clamped
        }
    }

    public mutating func reset() {
        self = .default
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, 0.0), 100.0)
    }
}

/// On-device noise analysis result for a video frame.
public struct VideoNoiseAnalysis: Equatable, Hashable, Sendable {
    public let lumaNoiseScore: Double
    public let chromaNoiseScore: Double
    public let severityLabel: String
    public let recommended: VideoDenoiseSettings

    public init(
        lumaNoiseScore: Double,
        chromaNoiseScore: Double,
        severityLabel: String,
        recommended: VideoDenoiseSettings
    ) {
        self.lumaNoiseScore = min(max(lumaNoiseScore, 0.0), 100.0)
        self.chromaNoiseScore = min(max(chromaNoiseScore, 0.0), 100.0)
        self.severityLabel = severityLabel
        self.recommended = recommended
    }
}
