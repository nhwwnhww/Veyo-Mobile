import Foundation

/// Standard 3-module grouping for Basic grading (shared by Photo and Video).
public enum BasicGradeGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case whiteBalance
    case tone
    case presence

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .whiteBalance: return "白平衡"
        case .tone: return "色调"
        case .presence: return "偏好"
        }
    }
}

/// Selectable basic grading parameters for the mobile video single-slider deck.
public enum GradeParameter: String, CaseIterable, Identifiable, Codable, Sendable {
    // 白平衡 (White Balance)
    case temperature
    case tint
    // 色调 (Tone)
    case exposure
    case contrast
    case highlights
    case shadows
    case whites
    case blacks
    // 偏好 (Presence)
    case texture
    case clarity
    case dehaze
    case vibrance
    case saturation

    public var id: String { rawValue }

    public var group: BasicGradeGroup {
        switch self {
        case .temperature, .tint:
            return .whiteBalance
        case .exposure, .contrast, .highlights, .shadows, .whites, .blacks:
            return .tone
        case .texture, .clarity, .dehaze, .vibrance, .saturation:
            return .presence
        }
    }

    public static func parameters(in group: BasicGradeGroup) -> [GradeParameter] {
        allCases.filter { $0.group == group }
    }

    public var displayName: String {
        switch self {
        case .temperature: "色温"
        case .tint: "色调"
        case .exposure: "曝光度"
        case .contrast: "对比度"
        case .highlights: "高光"
        case .shadows: "阴影"
        case .whites: "白色色阶"
        case .blacks: "黑色色阶"
        case .texture: "纹理"
        case .clarity: "清晰度"
        case .dehaze: "去朦胧"
        case .vibrance: "鲜艳度"
        case .saturation: "饱和度"
        }
    }

    public var englishName: String {
        switch self {
        case .temperature: "Temperature"
        case .tint: "Tint"
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .whites: "Whites"
        case .blacks: "Blacks"
        case .texture: "Texture"
        case .clarity: "Clarity"
        case .dehaze: "Dehaze"
        case .vibrance: "Vibrance"
        case .saturation: "Saturation"
        }
    }

    public var systemImage: String {
        switch self {
        case .temperature: "thermometer.medium"
        case .tint: "eyedropper.halffull"
        case .exposure: "sun.max"
        case .contrast: "circle.lefthalf.filled"
        case .highlights: "sun.haze"
        case .shadows: "moon.stars"
        case .whites: "circle.fill"
        case .blacks: "circle"
        case .texture: "square.grid.3x3"
        case .clarity: "rhombus.fill"
        case .dehaze: "aqi.medium"
        case .vibrance: "sparkle"
        case .saturation: "drop.halffull"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .exposure: BasicGradeSettings.exposureRange
        case .temperature, .tint, .contrast, .highlights, .shadows, .whites, .blacks,
             .texture, .clarity, .dehaze, .vibrance, .saturation:
            BasicGradeSettings.percentRange
        }
    }

    public var step: Double {
        switch self {
        case .exposure: 0.05
        case .temperature, .tint, .contrast, .highlights, .shadows, .whites, .blacks,
             .texture, .clarity, .dehaze, .vibrance, .saturation:
            1.0
        }
    }

    public func formattedValue(_ value: Double) -> String {
        switch self {
        case .exposure:
            let rounded = (value * 100).rounded() / 100
            if abs(rounded) < 0.005 { return "0.00 EV" }
            return String(format: "%+.2f EV", rounded)
        case .temperature, .tint, .contrast, .highlights, .shadows, .whites, .blacks,
             .texture, .clarity, .dehaze, .vibrance, .saturation:
            let rounded = Int(value.rounded())
            if rounded == 0 { return "0" }
            return String(format: "%+d", rounded)
        }
    }
}

/// Mobile basic color grading parameters aligned with `PrimaryGradeSettings` in desktop `Veyo`.
/// Field names and numerical ranges are kept identical for cross-platform grade portability.
public struct BasicGradeSettings: Codable, Equatable, Hashable, Sendable {
    public static let exposureRange: ClosedRange<Double> = -4.0...4.0
    public static let percentRange: ClosedRange<Double> = -100.0...100.0

    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var whites: Double
    public var blacks: Double
    public var temperature: Double
    public var tint: Double
    public var texture: Double
    public var clarity: Double
    public var dehaze: Double
    public var vibrance: Double
    public var saturation: Double

    public static let `default` = BasicGradeSettings()

    public var isDefault: Bool {
        self == .default
    }

    public init(
        exposure: Double = 0,
        contrast: Double = 0,
        highlights: Double = 0,
        shadows: Double = 0,
        whites: Double = 0,
        blacks: Double = 0,
        temperature: Double = 0,
        tint: Double = 0,
        texture: Double = 0,
        clarity: Double = 0,
        dehaze: Double = 0,
        vibrance: Double = 0,
        saturation: Double = 0
    ) {
        self.exposure = Self.clamp(exposure, to: Self.exposureRange)
        self.contrast = Self.clamp(contrast, to: Self.percentRange)
        self.highlights = Self.clamp(highlights, to: Self.percentRange)
        self.shadows = Self.clamp(shadows, to: Self.percentRange)
        self.whites = Self.clamp(whites, to: Self.percentRange)
        self.blacks = Self.clamp(blacks, to: Self.percentRange)
        self.temperature = Self.clamp(temperature, to: Self.percentRange)
        self.tint = Self.clamp(tint, to: Self.percentRange)
        self.texture = Self.clamp(texture, to: Self.percentRange)
        self.clarity = Self.clamp(clarity, to: Self.percentRange)
        self.dehaze = Self.clamp(dehaze, to: Self.percentRange)
        self.vibrance = Self.clamp(vibrance, to: Self.percentRange)
        self.saturation = Self.clamp(saturation, to: Self.percentRange)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0,
            to: Self.exposureRange
        )
        self.contrast = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0,
            to: Self.percentRange
        )
        self.highlights = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0,
            to: Self.percentRange
        )
        self.shadows = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0,
            to: Self.percentRange
        )
        self.whites = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .whites) ?? 0,
            to: Self.percentRange
        )
        self.blacks = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .blacks) ?? 0,
            to: Self.percentRange
        )
        self.temperature = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0,
            to: Self.percentRange
        )
        self.tint = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0,
            to: Self.percentRange
        )
        self.texture = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .texture) ?? 0,
            to: Self.percentRange
        )
        self.clarity = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .clarity) ?? 0,
            to: Self.percentRange
        )
        self.dehaze = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0,
            to: Self.percentRange
        )
        self.vibrance = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0,
            to: Self.percentRange
        )
        self.saturation = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0,
            to: Self.percentRange
        )
    }

    public subscript(parameter: GradeParameter) -> Double {
        get {
            switch parameter {
            case .exposure: exposure
            case .contrast: contrast
            case .highlights: highlights
            case .shadows: shadows
            case .whites: whites
            case .blacks: blacks
            case .temperature: temperature
            case .tint: tint
            case .texture: texture
            case .clarity: clarity
            case .dehaze: dehaze
            case .vibrance: vibrance
            case .saturation: saturation
            }
        }
        set {
            switch parameter {
            case .exposure: exposure = Self.clamp(newValue, to: Self.exposureRange)
            case .contrast: contrast = Self.clamp(newValue, to: Self.percentRange)
            case .highlights: highlights = Self.clamp(newValue, to: Self.percentRange)
            case .shadows: shadows = Self.clamp(newValue, to: Self.percentRange)
            case .whites: whites = Self.clamp(newValue, to: Self.percentRange)
            case .blacks: blacks = Self.clamp(newValue, to: Self.percentRange)
            case .temperature: temperature = Self.clamp(newValue, to: Self.percentRange)
            case .tint: tint = Self.clamp(newValue, to: Self.percentRange)
            case .texture: texture = Self.clamp(newValue, to: Self.percentRange)
            case .clarity: clarity = Self.clamp(newValue, to: Self.percentRange)
            case .dehaze: dehaze = Self.clamp(newValue, to: Self.percentRange)
            case .vibrance: vibrance = Self.clamp(newValue, to: Self.percentRange)
            case .saturation: saturation = Self.clamp(newValue, to: Self.percentRange)
            }
        }
    }

    public mutating func reset(parameter: GradeParameter? = nil) {
        if let parameter {
            self[parameter] = 0
        } else {
            self = .default
        }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
