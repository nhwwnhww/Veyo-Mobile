import Foundation

/// Phase 1 mobile CST input profile selector.
public enum ColorInputProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case canonLog3ToRec709
    case canonLog2ToRec709
    case appleLogToRec709
    case djiDLogMToRec709
    case djiHLGToRec709
    case off

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .canonLog3ToRec709: "C-Log3 → Rec.709"
        case .canonLog2ToRec709: "C-Log2 → Rec.709"
        case .appleLogToRec709: "Apple Log → Rec.709"
        case .djiDLogMToRec709: "DJI D-Log M → Rec.709"
        case .djiHLGToRec709: "DJI HLG → Rec.709"
        case .off: "关闭（原片）"
        }
    }

    public var pillLabel: String {
        switch self {
        case .canonLog3ToRec709: "C-Log3"
        case .canonLog2ToRec709: "C-Log2"
        case .appleLogToRec709: "Apple Log"
        case .djiDLogMToRec709: "D-Log M"
        case .djiHLGToRec709: "HLG"
        case .off: "关闭"
        }
    }

    public var detailLabel: String {
        switch self {
        case .canonLog3ToRec709: "Canon Log 3 / Cinema Gamut → Rec.709"
        case .canonLog2ToRec709: "Canon Log 2 / Cinema Gamut → Rec.709"
        case .appleLogToRec709: "Apple Log / Rec.2020 → Rec.709"
        case .djiDLogMToRec709: "DJI 10-bit D-Log M (Action 5 Pro) → Rec.709"
        case .djiHLGToRec709: "DJI 10-bit HLG (BT.2100 / Rec.2020) → Rec.709"
        case .off: "Rec.709 原片直通"
        }
    }

    public var isLog: Bool {
        switch self {
        case .canonLog3ToRec709, .canonLog2ToRec709, .appleLogToRec709, .djiDLogMToRec709, .djiHLGToRec709: true
        case .off: false
        }
    }
}

/// Optional highlight compression applied after linear gamut mapping when decoding scene-referred Log inputs.
public enum MobileToneMapping: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Pure colorimetric CST without highlight compression.
    case none
    /// C2-continuous tanh shoulder above linear 0.75 preserving 0..0.75 (including 18% grey) identically.
    case softRollOff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "关闭（精确 CST）"
        case .softRollOff: "高光柔和滚降"
        }
    }
}

public typealias VideoGradeSettings = MobileGradeConfiguration

/// Non-destructive video in/out trim range in seconds.
/// `endSeconds == nil` represents the full clip duration (untrimmed out-point).
public struct VideoTrimRange: Codable, Equatable, Hashable, Sendable {
    public var startSeconds: Double
    public var endSeconds: Double?

    public static let full = VideoTrimRange(startSeconds: 0, endSeconds: nil)

    public init(startSeconds: Double = 0, endSeconds: Double? = nil) {
        let clampedStart = (startSeconds.isFinite && startSeconds > 0) ? startSeconds : 0
        self.startSeconds = clampedStart
        if let end = endSeconds, end.isFinite, end > clampedStart {
            self.endSeconds = end
        } else {
            self.endSeconds = nil
        }
    }

    public var isDefault: Bool {
        startSeconds <= 1e-3 && endSeconds == nil
    }

    /// Resolves clamped `(start, end)` bounds for a known clip duration, enforcing `minimumDuration`.
    public func resolved(forDuration duration: Double, minimumDuration: Double = 0.2) -> (start: Double, end: Double) {
        guard duration.isFinite, duration > 0 else { return (0, 0) }
        let minDur = min(minimumDuration, duration)
        let rawStart = min(max(0, startSeconds), max(0, duration - minDur))
        let rawEnd: Double
        if let endSeconds, endSeconds.isFinite {
            rawEnd = min(max(endSeconds, rawStart + minDur), duration)
        } else {
            rawEnd = duration
        }
        return (rawStart, rawEnd)
    }

    public func isTrimmed(forDuration duration: Double) -> Bool {
        guard duration.isFinite, duration > 0 else { return false }
        let bounds = resolved(forDuration: duration)
        return bounds.start > 0.02 || (duration - bounds.end) > 0.02
    }
}

/// GPU-accelerated atmospheric effects for video grading (Black Mist Bloom, Film Grain, Bidirectional Vignette).
public struct VideoEffectsSettings: Codable, Equatable, Hashable, Sendable {
    /// Black Mist / highlight diffusion bloom strength (`0...100`).
    public var bloom: Double
    /// Organic temporal film grain strength (`0...100`).
    public var grain: Double
    /// Vignette (`-100...0` darkens corners; `0...100` lifts corners / de-vignettes lens falloff).
    public var vignette: Double

    public static let `default` = VideoEffectsSettings()

    public var isDefault: Bool {
        abs(bloom) < 1e-4 && abs(grain) < 1e-4 && abs(vignette) < 1e-4
    }

    public init(
        bloom: Double = 0,
        grain: Double = 0,
        vignette: Double = 0
    ) {
        self.bloom = Self.clamp(bloom, min: 0, max: 100)
        self.grain = Self.clamp(grain, min: 0, max: 100)
        self.vignette = Self.clamp(vignette, min: -100, max: 100)
    }

    public mutating func reset() {
        self = .default
    }

    private enum CodingKeys: String, CodingKey {
        case bloom
        case grain
        case vignette
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bloom = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .bloom) ?? 0, min: 0, max: 100)
        self.grain = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .grain) ?? 0, min: 0, max: 100)
        self.vignette = Self.clamp(try container.decodeIfPresent(Double.self, forKey: .vignette) ?? 0, min: -100, max: 100)
    }

    private static func clamp(_ value: Double, min low: Double, max high: Double) -> Double {
        guard value.isFinite else { return 0 }
        return Swift.min(Swift.max(value, low), high)
    }
}

/// Complete grading state for a clip in Veyo Mobile Phase 1.
public struct MobileGradeConfiguration: Codable, Equatable, Hashable, Sendable {
    public var inputProfile: ColorInputProfile
    public var toneMapping: MobileToneMapping
    public var basic: BasicGradeSettings
    public var lookPresetID: String?
    public var lutIntensity: Double
    public var toneCurve: ToneCurveSettings
    public var colorMixer: PhotoColorMixerSettings
    public var pointColor: PhotoPointColorSettings
    public var effects: VideoEffectsSettings
    public var denoise: VideoDenoiseSettings
    public var trimRange: VideoTrimRange
    public var masks: [VideoMaskLayer]

    public static let `default` = MobileGradeConfiguration()

    public var hasActiveLook: Bool {
        guard let lookPresetID, !lookPresetID.isEmpty else { return false }
        return lutIntensity > 1e-4
    }

    public var hasActiveMask: Bool {
        masks.contains { $0.isEnabled }
    }

    public var isDefault: Bool {
        inputProfile == .off
            && basic.isDefault
            && !hasActiveLook
            && (!toneCurve.isEnabled || toneCurve.isDefault)
            && (!colorMixer.isEnabled || colorMixer.isDefault)
            && (!pointColor.isEnabled || pointColor.isDefault)
            && effects.isDefault
            && denoise.isDefault
            && trimRange.isDefault
            && masks.isEmpty
    }

    public var isEdited: Bool {
        !isDefault
    }

    public init(
        inputProfile: ColorInputProfile = .off,
        toneMapping: MobileToneMapping = .softRollOff,
        basic: BasicGradeSettings = .default,
        lookPresetID: String? = nil,
        lutIntensity: Double = 1.0,
        toneCurve: ToneCurveSettings = .default,
        colorMixer: PhotoColorMixerSettings = .default,
        pointColor: PhotoPointColorSettings = .default,
        effects: VideoEffectsSettings = .default,
        denoise: VideoDenoiseSettings = .default,
        trimRange: VideoTrimRange = .full,
        masks: [VideoMaskLayer] = []
    ) {
        self.inputProfile = inputProfile
        self.toneMapping = toneMapping
        self.basic = basic
        self.lookPresetID = (lookPresetID?.isEmpty == true) ? nil : lookPresetID
        self.lutIntensity = Self.clampIntensity(lutIntensity)
        self.toneCurve = toneCurve
        self.colorMixer = colorMixer
        self.pointColor = pointColor
        self.effects = effects
        self.denoise = denoise
        self.trimRange = trimRange
        self.masks = masks
    }

    private enum CodingKeys: String, CodingKey {
        case inputProfile
        case toneMapping
        case basic
        case lookPresetID
        case lutIntensity
        case toneCurve
        case colorMixer
        case pointColor
        case effects
        case denoise
        case trimRange
        case masks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.inputProfile = try container.decodeIfPresent(ColorInputProfile.self, forKey: .inputProfile) ?? .off
        self.toneMapping = try container.decodeIfPresent(MobileToneMapping.self, forKey: .toneMapping) ?? .softRollOff
        self.basic = try container.decodeIfPresent(BasicGradeSettings.self, forKey: .basic) ?? .default
        let rawLookID = try container.decodeIfPresent(String.self, forKey: .lookPresetID)
        self.lookPresetID = (rawLookID?.isEmpty == true) ? nil : rawLookID
        let rawIntensity = try container.decodeIfPresent(Double.self, forKey: .lutIntensity) ?? 1.0
        self.lutIntensity = Self.clampIntensity(rawIntensity)
        self.toneCurve = try container.decodeIfPresent(ToneCurveSettings.self, forKey: .toneCurve) ?? .default
        self.colorMixer = try container.decodeIfPresent(PhotoColorMixerSettings.self, forKey: .colorMixer) ?? .default
        self.pointColor = try container.decodeIfPresent(PhotoPointColorSettings.self, forKey: .pointColor) ?? .default
        self.effects = try container.decodeIfPresent(VideoEffectsSettings.self, forKey: .effects) ?? .default
        self.denoise = try container.decodeIfPresent(VideoDenoiseSettings.self, forKey: .denoise) ?? .default
        self.trimRange = try container.decodeIfPresent(VideoTrimRange.self, forKey: .trimRange) ?? .full
        self.masks = try container.decodeIfPresent([VideoMaskLayer].self, forKey: .masks) ?? []
    }

    private static func clampIntensity(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.0), 1.0)
    }
}
