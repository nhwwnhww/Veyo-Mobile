import Foundation

/// Selectable Phase 1 basic grading parameters for the mobile single-slider deck.
public enum GradeParameter: String, CaseIterable, Identifiable, Codable, Sendable {
    case exposure
    case contrast
    case highlights
    case shadows
    case saturation
    case temperature
    case tint

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .exposure: "曝光"
        case .contrast: "对比度"
        case .highlights: "高光"
        case .shadows: "阴影"
        case .saturation: "饱和度"
        case .temperature: "色温"
        case .tint: "色调"
        }
    }

    public var englishName: String {
        switch self {
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .saturation: "Saturation"
        case .temperature: "Temperature"
        case .tint: "Tint"
        }
    }

    public var systemImage: String {
        switch self {
        case .exposure: "sun.max"
        case .contrast: "circle.lefthalf.filled"
        case .highlights: "sun.haze"
        case .shadows: "moon.stars"
        case .saturation: "drop.halffull"
        case .temperature: "thermometer.medium"
        case .tint: "eyedropper.halffull"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .exposure: BasicGradeSettings.exposureRange
        case .contrast, .highlights, .shadows, .temperature, .tint, .saturation:
            BasicGradeSettings.percentRange
        }
    }

    public var step: Double {
        switch self {
        case .exposure: 0.05
        case .contrast, .highlights, .shadows, .temperature, .tint, .saturation: 1.0
        }
    }

    public func formattedValue(_ value: Double) -> String {
        switch self {
        case .exposure:
            let rounded = (value * 100).rounded() / 100
            if abs(rounded) < 0.005 { return "0.00 EV" }
            return String(format: "%+.2f EV", rounded)
        case .contrast, .highlights, .shadows, .temperature, .tint, .saturation:
            let rounded = Int(value.rounded())
            if rounded == 0 { return "0" }
            return String(format: "%+d", rounded)
        }
    }
}

/// Phase 1 mobile basic color grading parameters aligned with `PrimaryGradeSettings` in desktop `Veyo`.
/// Field names and numerical ranges are kept identical for cross-platform grade portability.
public struct BasicGradeSettings: Codable, Equatable, Hashable, Sendable {
    public static let exposureRange: ClosedRange<Double> = -4.0...4.0
    public static let percentRange: ClosedRange<Double> = -100.0...100.0

    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var tint: Double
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
        temperature: Double = 0,
        tint: Double = 0,
        saturation: Double = 0
    ) {
        self.exposure = Self.clamp(exposure, to: Self.exposureRange)
        self.contrast = Self.clamp(contrast, to: Self.percentRange)
        self.highlights = Self.clamp(highlights, to: Self.percentRange)
        self.shadows = Self.clamp(shadows, to: Self.percentRange)
        self.temperature = Self.clamp(temperature, to: Self.percentRange)
        self.tint = Self.clamp(tint, to: Self.percentRange)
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
        self.temperature = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0,
            to: Self.percentRange
        )
        self.tint = Self.clamp(
            try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0,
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
            case .saturation: saturation
            case .temperature: temperature
            case .tint: tint
            }
        }
        set {
            switch parameter {
            case .exposure: exposure = Self.clamp(newValue, to: Self.exposureRange)
            case .contrast: contrast = Self.clamp(newValue, to: Self.percentRange)
            case .highlights: highlights = Self.clamp(newValue, to: Self.percentRange)
            case .shadows: shadows = Self.clamp(newValue, to: Self.percentRange)
            case .saturation: saturation = Self.clamp(newValue, to: Self.percentRange)
            case .temperature: temperature = Self.clamp(newValue, to: Self.percentRange)
            case .tint: tint = Self.clamp(newValue, to: Self.percentRange)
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
