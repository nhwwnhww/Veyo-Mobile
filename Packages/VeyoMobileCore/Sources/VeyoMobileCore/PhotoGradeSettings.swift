import Foundation

/// Single-handed basic grading parameters for Photo Develop in Veyo Mobile.
public enum PhotoGradeParameter: String, CaseIterable, Identifiable, Codable, Sendable {
    case exposure
    case contrast
    case highlights
    case shadows
    case temperature
    case saturation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .exposure: return "曝光"
        case .contrast: return "对比度"
        case .highlights: return "高光"
        case .shadows: return "阴影"
        case .temperature: return "色温"
        case .saturation: return "饱和度"
        }
    }

    public var systemImage: String {
        switch self {
        case .exposure: return "sun.max"
        case .contrast: return "circle.lefthalf.filled"
        case .highlights: return "sparkles"
        case .shadows: return "moon.stars"
        case .temperature: return "thermometer.medium"
        case .saturation: return "drop.halffull"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .exposure: return -4.0...4.0
        case .contrast, .highlights, .shadows, .temperature, .saturation:
            return -100.0...100.0
        }
    }

    public var step: Double {
        switch self {
        case .exposure: return 0.05
        case .contrast, .highlights, .shadows, .temperature, .saturation:
            return 1.0
        }
    }

    public var defaultValue: Double { 0.0 }

    public func formattedValue(_ value: Double) -> String {
        switch self {
        case .exposure:
            return String(format: "%+.2f EV", value)
        case .contrast, .highlights, .shadows, .temperature, .saturation:
            let rounded = Int(value.rounded())
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        }
    }
}

/// Supported crop aspect ratio presets in Photo Develop.
public enum PhotoCropAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case free
    case original
    case ratio1x1
    case ratio4x5
    case ratio3x2
    case ratio16x9
    case ratio9x16

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .free: return "自由"
        case .original: return "原图"
        case .ratio1x1: return "1:1"
        case .ratio4x5: return "4:5"
        case .ratio3x2: return "3:2"
        case .ratio16x9: return "16:9"
        case .ratio9x16: return "9:16"
        }
    }

    /// Target width / height ratio, or `nil` for freeform.
    public func numericRatio(sourceAspect: Double) -> Double? {
        switch self {
        case .free:
            return nil
        case .original:
            return sourceAspect > 0 ? sourceAspect : 1.5
        case .ratio1x1:
            return 1.0
        case .ratio4x5:
            return 4.0 / 5.0
        case .ratio3x2:
            return 3.0 / 2.0
        case .ratio16x9:
            return 16.0 / 9.0
        case .ratio9x16:
            return 9.0 / 16.0
        }
    }
}

/// Normalized `[0, 1]` top-left origin crop rectangle stored non-destructively in the project JSON.
public struct NormalizedCropRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = NormalizedCropRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        let clampedW = min(max(width, 0.05), 1.0)
        let clampedH = min(max(height, 0.05), 1.0)
        let clampedX = min(max(x, 0.0), 1.0 - clampedW)
        let clampedY = min(max(y, 0.0), 1.0 - clampedH)
        self.x = clampedX
        self.y = clampedY
        self.width = clampedW
        self.height = clampedH
    }

    public var isCropped: Bool {
        abs(x) > 0.001 || abs(y) > 0.001 || abs(width - 1.0) > 0.001 || abs(height - 1.0) > 0.001
    }

    /// Computes the largest centered crop rectangle matching `aspect` for a rotated image of `sourceAspect = width / height`.
    public static func centered(for aspect: PhotoCropAspectRatio, sourceAspect: Double) -> NormalizedCropRect {
        guard let target = aspect.numericRatio(sourceAspect: sourceAspect), target > 0, sourceAspect > 0 else {
            return .full
        }
        // In normalized [0, 1] x [0, 1] space, physical ratio is (normW * sourceW) / (normH * sourceH) = target
        // So normW / normH = target / sourceAspect.
        let normRatio = target / sourceAspect
        if normRatio >= 1.0 {
            let normW = 1.0
            let normH = min(1.0, 1.0 / normRatio)
            return NormalizedCropRect(x: 0, y: (1.0 - normH) * 0.5, width: normW, height: normH)
        } else {
            let normH = 1.0
            let normW = min(1.0, normRatio)
            return NormalizedCropRect(x: (1.0 - normW) * 0.5, y: 0, width: normW, height: normH)
        }
    }

    /// Returns expected pixel dimensions after applying this crop to an already-rotated image.
    public func croppedDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let w = max(1, Int((Double(sourceWidth) * width).rounded()))
        let h = max(1, Int((Double(sourceHeight) * height).rounded()))
        return (w, h)
    }
}

/// Supported AI segmentation mask categories for local Photo Develop grading.
public enum PhotoMaskKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case subject
    case people
    case background
    case sky

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .subject: return "主体"
        case .people: return "人物"
        case .background: return "背景"
        case .sky: return "天空"
        }
    }

    public var systemImage: String {
        switch self {
        case .subject: return "viewfinder"
        case .people: return "person.2.fill"
        case .background: return "rectangle.dashed"
        case .sky: return "cloud.sun.fill"
        }
    }

    public var notDetectedMessage: String {
        switch self {
        case .subject: return "未检测到主体"
        case .people: return "未检测到人物"
        case .background: return "未检测到主体，无法生成背景"
        case .sky: return "未检测到天空区域"
        }
    }
}

/// Non-destructive local grading parameters for a single mask layer.
public struct PhotoMaskAdjustments: Codable, Equatable, Hashable, Sendable {
    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var saturation: Double

    public static let zero = PhotoMaskAdjustments()

    public init(
        exposure: Double = 0,
        contrast: Double = 0,
        highlights: Double = 0,
        shadows: Double = 0,
        temperature: Double = 0,
        saturation: Double = 0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.temperature = temperature
        self.saturation = saturation
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, temperature, saturation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        self.contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        self.highlights = try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        self.shadows = try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        self.saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
    }

    public var isDefault: Bool {
        abs(exposure) <= 0.001 &&
        abs(contrast) <= 0.001 &&
        abs(highlights) <= 0.001 &&
        abs(shadows) <= 0.001 &&
        abs(temperature) <= 0.001 &&
        abs(saturation) <= 0.001
    }

    public func value(for parameter: PhotoGradeParameter) -> Double {
        switch parameter {
        case .exposure: return exposure
        case .contrast: return contrast
        case .highlights: return highlights
        case .shadows: return shadows
        case .temperature: return temperature
        case .saturation: return saturation
        }
    }

    public mutating func setValue(_ value: Double, for parameter: PhotoGradeParameter) {
        let range = parameter.range
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        switch parameter {
        case .exposure: exposure = clamped
        case .contrast: contrast = clamped
        case .highlights: highlights = clamped
        case .shadows: shadows = clamped
        case .temperature: temperature = clamped
        case .saturation: saturation = clamped
        }
    }
}

/// A single AI mask layer stored in project JSON (lightweight params only; mask pixels cached on demand).
public struct PhotoMaskLayer: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var kind: PhotoMaskKind
    public var name: String
    public var isEnabled: Bool
    public var isInverted: Bool
    public var adjustments: PhotoMaskAdjustments

    public init(
        id: UUID = UUID(),
        kind: PhotoMaskKind,
        name: String? = nil,
        isEnabled: Bool = true,
        isInverted: Bool = false,
        adjustments: PhotoMaskAdjustments = .zero
    ) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.title
        self.isEnabled = isEnabled
        self.isInverted = isInverted
        self.adjustments = adjustments
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, isEnabled, isInverted, adjustments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try container.decodeIfPresent(PhotoMaskKind.self, forKey: .kind) ?? .subject
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? self.kind.title
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.isInverted = try container.decodeIfPresent(Bool.self, forKey: .isInverted) ?? false
        self.adjustments = try container.decodeIfPresent(PhotoMaskAdjustments.self, forKey: .adjustments) ?? .zero
    }
}

/// Non-destructive basic grading + crop + rotation + AI mask layers for a photo asset.
public struct PhotoGradeSettings: Codable, Equatable, Hashable, Sendable {
    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var saturation: Double
    public var crop: NormalizedCropRect
    public var cropAspect: PhotoCropAspectRatio
    /// Clockwise 90-degree increments in `[0, 1, 2, 3]`.
    public var rotationQuarterTurns: Int
    public var masks: [PhotoMaskLayer]

    public static let `default` = PhotoGradeSettings()

    public init(
        exposure: Double = 0,
        contrast: Double = 0,
        highlights: Double = 0,
        shadows: Double = 0,
        temperature: Double = 0,
        saturation: Double = 0,
        crop: NormalizedCropRect = .full,
        cropAspect: PhotoCropAspectRatio = .free,
        rotationQuarterTurns: Int = 0,
        masks: [PhotoMaskLayer] = []
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.temperature = temperature
        self.saturation = saturation
        self.crop = crop
        self.cropAspect = cropAspect
        self.rotationQuarterTurns = ((rotationQuarterTurns % 4) + 4) % 4
        self.masks = masks
    }

    private enum CodingKeys: String, CodingKey {
        case exposure
        case contrast
        case highlights
        case shadows
        case temperature
        case saturation
        case crop
        case cropAspect
        case rotationQuarterTurns
        case masks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        self.contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        self.highlights = try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        self.shadows = try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        self.saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        self.crop = try container.decodeIfPresent(NormalizedCropRect.self, forKey: .crop) ?? .full
        self.cropAspect = try container.decodeIfPresent(PhotoCropAspectRatio.self, forKey: .cropAspect) ?? .free
        let turns = try container.decodeIfPresent(Int.self, forKey: .rotationQuarterTurns) ?? 0
        self.rotationQuarterTurns = ((turns % 4) + 4) % 4
        self.masks = try container.decodeIfPresent([PhotoMaskLayer].self, forKey: .masks) ?? []
    }

    public var hasBasicAdjustments: Bool {
        abs(exposure) > 0.001 ||
        abs(contrast) > 0.001 ||
        abs(highlights) > 0.001 ||
        abs(shadows) > 0.001 ||
        abs(temperature) > 0.001 ||
        abs(saturation) > 0.001
    }

    public var hasCropOrRotation: Bool {
        crop.isCropped || (rotationQuarterTurns % 4) != 0
    }

    public var hasMaskAdjustments: Bool {
        masks.contains { $0.isEnabled && !$0.adjustments.isDefault }
    }

    public var isDefault: Bool {
        !hasBasicAdjustments && !hasCropOrRotation && masks.isEmpty
    }

    public func value(for parameter: PhotoGradeParameter) -> Double {
        switch parameter {
        case .exposure: return exposure
        case .contrast: return contrast
        case .highlights: return highlights
        case .shadows: return shadows
        case .temperature: return temperature
        case .saturation: return saturation
        }
    }

    public mutating func setValue(_ value: Double, for parameter: PhotoGradeParameter) {
        let range = parameter.range
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        switch parameter {
        case .exposure: exposure = clamped
        case .contrast: contrast = clamped
        case .highlights: highlights = clamped
        case .shadows: shadows = clamped
        case .temperature: temperature = clamped
        case .saturation: saturation = clamped
        }
    }

    public mutating func resetBasic() {
        exposure = 0
        contrast = 0
        highlights = 0
        shadows = 0
        temperature = 0
        saturation = 0
    }

    public mutating func resetCrop() {
        crop = .full
        cropAspect = .free
        rotationQuarterTurns = 0
    }

    public mutating func resetMasks() {
        masks.removeAll()
    }

    public mutating func resetAll() {
        resetBasic()
        resetCrop()
        resetMasks()
    }
}

/// Output image container formats supported by Photo Export.
public enum PhotoExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case jpeg
    case heic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .jpeg: return "JPEG (95%)"
        case .heic: return "HEIC (10-bit 兼容)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        }
    }

    public var subtitle: String {
        switch self {
        case .jpeg: return "通用分享與微信/相冊最佳相容"
        case .heic: return "高畫質、檔案更小、保留 Display P3"
        }
    }
}
