import Foundation

/// Single-handed basic grading parameters for Photo Develop in Veyo Mobile.
public enum PhotoGradeParameter: String, CaseIterable, Identifiable, Codable, Sendable {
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

    public static func parameters(in group: BasicGradeGroup) -> [PhotoGradeParameter] {
        allCases.filter { $0.group == group }
    }

    public var title: String {
        switch self {
        case .temperature: return "色温"
        case .tint: return "色调"
        case .exposure: return "曝光度"
        case .contrast: return "对比度"
        case .highlights: return "高光"
        case .shadows: return "阴影"
        case .whites: return "白色色阶"
        case .blacks: return "黑色色阶"
        case .texture: return "纹理"
        case .clarity: return "清晰度"
        case .dehaze: return "去朦胧"
        case .vibrance: return "鲜艳度"
        case .saturation: return "饱和度"
        }
    }

    public var systemImage: String {
        switch self {
        case .temperature: return "thermometer.medium"
        case .tint: return "paintpalette"
        case .exposure: return "sun.max"
        case .contrast: return "circle.lefthalf.filled"
        case .highlights: return "sparkles"
        case .shadows: return "moon.stars"
        case .whites: return "circle.fill"
        case .blacks: return "circle"
        case .texture: return "square.grid.3x3"
        case .clarity: return "rhombus.fill"
        case .dehaze: return "aqi.medium"
        case .vibrance: return "sparkle"
        case .saturation: return "drop.halffull"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .exposure: return -4.0...4.0
        case .temperature, .tint, .contrast, .highlights, .shadows, .whites, .blacks,
             .texture, .clarity, .dehaze, .vibrance, .saturation:
            return -100.0...100.0
        }
    }

    public var step: Double {
        switch self {
        case .exposure: return 0.05
        case .temperature, .tint, .contrast, .highlights, .shadows, .whites, .blacks,
             .texture, .clarity, .dehaze, .vibrance, .saturation:
            return 1.0
        }
    }

    public var defaultValue: Double { 0.0 }

    public func formattedValue(_ value: Double) -> String {
        switch self {
        case .exposure:
            return String(format: "%+.2f EV", value)
        case .temperature, .tint, .contrast, .highlights, .shadows, .whites, .blacks,
             .texture, .clarity, .dehaze, .vibrance, .saturation:
            let rounded = Int(value.rounded())
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        }
    }
}

/// Camera-style White Balance presets aligned with Veyo's `CITemperatureAndTint` pipeline.
public enum PhotoWhiteBalancePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case asShot
    case auto
    case daylight
    case cloudy
    case shade
    case flash
    case tungsten
    case fluorescent

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .asShot: return "原片"
        case .auto: return "自动"
        case .daylight: return "日光"
        case .cloudy: return "阴天"
        case .shade: return "阴影"
        case .flash: return "闪光灯"
        case .tungsten: return "钨丝灯"
        case .fluorescent: return "荧光灯"
        }
    }

    public var systemImage: String {
        switch self {
        case .asShot: return "camera.aperture"
        case .auto: return "wand.and.stars"
        case .daylight: return "sun.max"
        case .cloudy: return "cloud"
        case .shade: return "cloud.sun"
        case .flash: return "bolt.fill"
        case .tungsten: return "lightbulb"
        case .fluorescent: return "light.strip.2"
        }
    }

    /// Relative `(temperature, tint)` values in `-100...100`, or `nil` for `.auto` (computed dynamically).
    public var fixedParameters: (temperature: Double, tint: Double)? {
        switch self {
        case .asShot: return (0, 0)
        case .auto: return nil
        case .daylight: return (4, 2)
        case .cloudy: return (16, 4)
        case .shade: return (28, 6)
        case .flash: return (10, 2)
        case .tungsten: return (-45, -4)
        case .fluorescent: return (-18, 16)
        }
    }

    /// Returns the matching fixed preset for the current `(temperature, tint)` pair, if any.
    public static func matching(temperature: Double, tint: Double) -> PhotoWhiteBalancePreset? {
        for preset in allCases {
            guard let params = preset.fixedParameters else { continue }
            if abs(temperature - params.temperature) <= 0.5 && abs(tint - params.tint) <= 0.5 {
                return preset
            }
        }
        return nil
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
    case brush

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .subject: return "主体"
        case .people: return "人物"
        case .background: return "背景"
        case .sky: return "天空"
        case .brush: return "画笔"
        }
    }

    public var systemImage: String {
        switch self {
        case .subject: return "viewfinder"
        case .people: return "person.2.fill"
        case .background: return "rectangle.dashed"
        case .sky: return "cloud.sun.fill"
        case .brush: return "paintbrush.pointed.fill"
        }
    }

    public var notDetectedMessage: String {
        switch self {
        case .subject: return "未检测到主体"
        case .people: return "未检测到人物"
        case .background: return "未检测到主体，无法生成背景"
        case .sky: return "未检测到天空区域"
        case .brush: return "画笔遮罩已就绪"
        }
    }
}

/// Resolution-independent normalized point in unrotated source image coordinates (`0...1`, top-left origin).
public struct MaskNormalizedPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawX = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        let rawY = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        self.init(x: rawX, y: rawY)
    }
}

/// Brush additive or subtractive mode on a mask layer.
public enum MaskBrushMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case add
    case subtract

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .add: return "+ 添加"
        case .subtract: return "− 擦除"
        }
    }
}

/// Mask brush behavior: precision soft manual, color-aware smart brush, or 1-finger smart box contour select.
public enum MaskBrushStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case precision
    case smart
    case smartBox

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .precision: return "精细抠"
        case .smart: return "智能抠"
        case .smartBox: return "框选"
        }
    }
}

/// Single resolution-independent vector brush stroke persisted inside `PhotoMaskLayer.strokes`.
public struct PhotoMaskStroke: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var mode: MaskBrushMode
    public var style: MaskBrushStyle
    public var points: [MaskNormalizedPoint]
    /// Normalized brush radius relative to the source image's longer edge (`0.008...0.18`).
    public var radius: Double
    /// Soft edge feathering (`0...1`).
    public var feather: Double
    /// Color tolerance for `.smart` auto-masking (`0...1`).
    public var tolerance: Double
    /// Linear/DisplayP3 RGB sampled at stroke start for `.smart` mode (`[r, g, b]` in `0...1`).
    public var seedColorRGB: [Float]?

    public init(
        id: UUID = UUID(),
        mode: MaskBrushMode = .add,
        style: MaskBrushStyle = .precision,
        points: [MaskNormalizedPoint] = [],
        radius: Double = 0.045,
        feather: Double = 0.45,
        tolerance: Double = 0.35,
        seedColorRGB: [Float]? = nil
    ) {
        self.id = id
        self.mode = mode
        self.style = style
        self.points = points
        self.radius = min(max(radius, 0.008), 0.18)
        self.feather = min(max(feather, 0.0), 1.0)
        self.tolerance = min(max(tolerance, 0.0), 1.0)
        self.seedColorRGB = seedColorRGB
    }

    private enum CodingKeys: String, CodingKey {
        case id, mode, style, points, radius, feather, tolerance, seedColorRGB
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.mode = try container.decodeIfPresent(MaskBrushMode.self, forKey: .mode) ?? .add
        self.style = try container.decodeIfPresent(MaskBrushStyle.self, forKey: .style) ?? .precision
        self.points = try container.decodeIfPresent([MaskNormalizedPoint].self, forKey: .points) ?? []
        let r = try container.decodeIfPresent(Double.self, forKey: .radius) ?? 0.045
        self.radius = min(max(r, 0.008), 0.18)
        let f = try container.decodeIfPresent(Double.self, forKey: .feather) ?? 0.45
        self.feather = min(max(f, 0.0), 1.0)
        let tol = try container.decodeIfPresent(Double.self, forKey: .tolerance) ?? 0.35
        self.tolerance = min(max(tol, 0.0), 1.0)
        self.seedColorRGB = try container.decodeIfPresent([Float].self, forKey: .seedColorRGB)
    }
}

/// Non-destructive local grading parameters for a single mask layer.
public struct PhotoMaskAdjustments: Codable, Equatable, Hashable, Sendable {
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
    public var toneCurve: ToneCurveSettings
    public var colorMixer: PhotoColorMixerSettings
    public var pointColor: PhotoPointColorSettings

    public static let zero = PhotoMaskAdjustments()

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
        saturation: Double = 0,
        toneCurve: ToneCurveSettings = .default,
        colorMixer: PhotoColorMixerSettings = .default,
        pointColor: PhotoPointColorSettings = .default
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
        self.temperature = temperature
        self.tint = tint
        self.texture = texture
        self.clarity = clarity
        self.dehaze = dehaze
        self.vibrance = vibrance
        self.saturation = saturation
        self.toneCurve = toneCurve
        self.colorMixer = colorMixer
        self.pointColor = pointColor
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, whites, blacks
        case temperature, tint, texture, clarity, dehaze, vibrance, saturation
        case toneCurve, colorMixer, pointColor
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        self.contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        self.highlights = try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        self.shadows = try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        self.whites = try container.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        self.blacks = try container.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        self.tint = try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        self.texture = try container.decodeIfPresent(Double.self, forKey: .texture) ?? 0
        self.clarity = try container.decodeIfPresent(Double.self, forKey: .clarity) ?? 0
        self.dehaze = try container.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0
        self.vibrance = try container.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0
        self.saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        self.toneCurve = try container.decodeIfPresent(ToneCurveSettings.self, forKey: .toneCurve) ?? .default
        self.colorMixer = try container.decodeIfPresent(PhotoColorMixerSettings.self, forKey: .colorMixer) ?? .default
        self.pointColor = try container.decodeIfPresent(PhotoPointColorSettings.self, forKey: .pointColor) ?? .default
    }

    public var hasBasicAdjustments: Bool {
        abs(exposure) > 0.001 ||
        abs(contrast) > 0.001 ||
        abs(highlights) > 0.001 ||
        abs(shadows) > 0.001 ||
        abs(whites) > 0.001 ||
        abs(blacks) > 0.001 ||
        abs(temperature) > 0.001 ||
        abs(tint) > 0.001 ||
        abs(texture) > 0.001 ||
        abs(clarity) > 0.001 ||
        abs(dehaze) > 0.001 ||
        abs(vibrance) > 0.001 ||
        abs(saturation) > 0.001
    }

    public var hasToneCurveAdjustments: Bool {
        toneCurve.isEnabled && !toneCurve.isDefault
    }

    public var hasColorMixerAdjustments: Bool {
        colorMixer.isEnabled && !colorMixer.isDefault
    }

    public var hasPointColorAdjustments: Bool {
        pointColor.isEnabled && !pointColor.isDefault
    }

    public var isDefault: Bool {
        !hasBasicAdjustments &&
        !hasToneCurveAdjustments &&
        !hasColorMixerAdjustments &&
        !hasPointColorAdjustments
    }

    public func value(for parameter: PhotoGradeParameter) -> Double {
        switch parameter {
        case .exposure: return exposure
        case .contrast: return contrast
        case .highlights: return highlights
        case .shadows: return shadows
        case .whites: return whites
        case .blacks: return blacks
        case .temperature: return temperature
        case .tint: return tint
        case .texture: return texture
        case .clarity: return clarity
        case .dehaze: return dehaze
        case .vibrance: return vibrance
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
        case .whites: whites = clamped
        case .blacks: blacks = clamped
        case .temperature: temperature = clamped
        case .tint: tint = clamped
        case .texture: texture = clamped
        case .clarity: clarity = clamped
        case .dehaze: dehaze = clamped
        case .vibrance: vibrance = clamped
        case .saturation: saturation = clamped
        }
    }
}

/// A single AI or manual brush mask layer stored in project JSON (lightweight params + vector strokes).
public struct PhotoMaskLayer: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var kind: PhotoMaskKind
    public var name: String
    public var isEnabled: Bool
    public var isInverted: Bool
    public var adjustments: PhotoMaskAdjustments
    public var strokes: [PhotoMaskStroke]

    public init(
        id: UUID = UUID(),
        kind: PhotoMaskKind,
        name: String? = nil,
        isEnabled: Bool = true,
        isInverted: Bool = false,
        adjustments: PhotoMaskAdjustments = .zero,
        strokes: [PhotoMaskStroke] = []
    ) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.title
        self.isEnabled = isEnabled
        self.isInverted = isInverted
        self.adjustments = adjustments
        self.strokes = strokes
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, isEnabled, isInverted, adjustments, strokes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try container.decodeIfPresent(PhotoMaskKind.self, forKey: .kind) ?? .subject
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? self.kind.title
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.isInverted = try container.decodeIfPresent(Bool.self, forKey: .isInverted) ?? false
        self.adjustments = try container.decodeIfPresent(PhotoMaskAdjustments.self, forKey: .adjustments) ?? .zero
        self.strokes = try container.decodeIfPresent([PhotoMaskStroke].self, forKey: .strokes) ?? []
    }
}

/// EXIF lens and camera metadata extracted during photo decode for automatic lens correction.
public struct PhotoLensMetadata: Equatable, Hashable, Sendable {
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensMake: String?
    public var lensModel: String?
    public var focalLengthMM: Double?
    public var apertureFNumber: Double?
    public var hasEmbeddedRAWLensCorrection: Bool

    public static let empty = PhotoLensMetadata()

    public init(
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensMake: String? = nil,
        lensModel: String? = nil,
        focalLengthMM: Double? = nil,
        apertureFNumber: Double? = nil,
        hasEmbeddedRAWLensCorrection: Bool = false
    ) {
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensMake = lensMake
        self.lensModel = lensModel
        self.focalLengthMM = focalLengthMM
        self.apertureFNumber = apertureFNumber
        self.hasEmbeddedRAWLensCorrection = hasEmbeddedRAWLensCorrection
    }

    public var displayLensName: String {
        if let lens = lensModel?.trimmingCharacters(in: .whitespacesAndNewlines), !lens.isEmpty {
            return lens
        }
        if let camera = cameraModel?.trimmingCharacters(in: .whitespacesAndNewlines), !camera.isEmpty {
            return camera
        }
        return "未识别镜头"
    }

    public var shootingSummaryText: String? {
        var parts: [String] = []
        if let fl = focalLengthMM, fl > 0.5 {
            if abs(fl.rounded() - fl) < 0.05 {
                parts.append("\(Int(fl.rounded()))mm")
            } else {
                parts.append(String(format: "%.1fmm", fl))
            }
        }
        if let f = apertureFNumber, f > 0.1 {
            parts.append(String(format: "f/%.1f", f))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Manual fine-tuning parameters in the Photo Develop Lens Correction (Optics) panel.
public enum PhotoLensParameter: String, CaseIterable, Identifiable, Codable, Sendable {
    case distortion
    case vignetting
    case defringe

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .distortion: return "畸变"
        case .vignetting: return "暗角"
        case .defringe: return "去紫边/绿边"
        }
    }

    public var systemImage: String {
        switch self {
        case .distortion: return "camera.metering.matrix"
        case .vignetting: return "circle.dashed"
        case .defringe: return "sparkles.rectangle.stack"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .distortion, .vignetting: return -100.0...100.0
        case .defringe: return 0.0...100.0
        }
    }

    public var step: Double { 1.0 }

    public var defaultValue: Double {
        switch self {
        case .distortion, .vignetting: return 0.0
        case .defringe: return 50.0
        }
    }

    public func formattedValue(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        switch self {
        case .distortion, .vignetting:
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        case .defringe:
            return "\(rounded)%"
        }
    }
}

/// Non-destructive optical lens profile correction and chromatic aberration removal settings.
public struct PhotoLensCorrectionSettings: Codable, Equatable, Hashable, Sendable {
    public var isProfileCorrectionEnabled: Bool
    public var removeChromaticAberration: Bool
    /// Explicit profile override ID; `nil` means automatic EXIF / RAW matching.
    public var selectedProfileID: String?
    /// Manual radial distortion fine-tune in `-100...100`.
    public var distortionAmount: Double
    /// Manual radial vignette fine-tune in `-100...100`.
    public var vignetteAmount: Double
    /// Purple/green chromatic fringe suppression strength in `0...100` (default `50`).
    public var defringeStrength: Double

    public static let `default` = PhotoLensCorrectionSettings()

    public init(
        isProfileCorrectionEnabled: Bool = false,
        removeChromaticAberration: Bool = false,
        selectedProfileID: String? = nil,
        distortionAmount: Double = 0.0,
        vignetteAmount: Double = 0.0,
        defringeStrength: Double = 50.0
    ) {
        self.isProfileCorrectionEnabled = isProfileCorrectionEnabled
        self.removeChromaticAberration = removeChromaticAberration
        self.selectedProfileID = selectedProfileID
        self.distortionAmount = min(max(distortionAmount, -100.0), 100.0)
        self.vignetteAmount = min(max(vignetteAmount, -100.0), 100.0)
        self.defringeStrength = min(max(defringeStrength, 0.0), 100.0)
    }

    private enum CodingKeys: String, CodingKey {
        case isProfileCorrectionEnabled
        case removeChromaticAberration
        case selectedProfileID
        case distortionAmount
        case vignetteAmount
        case defringeStrength
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isProfileCorrectionEnabled = try container.decodeIfPresent(Bool.self, forKey: .isProfileCorrectionEnabled) ?? false
        self.removeChromaticAberration = try container.decodeIfPresent(Bool.self, forKey: .removeChromaticAberration) ?? false
        self.selectedProfileID = try container.decodeIfPresent(String.self, forKey: .selectedProfileID)
        let rawDist = try container.decodeIfPresent(Double.self, forKey: .distortionAmount) ?? 0.0
        self.distortionAmount = min(max(rawDist, -100.0), 100.0)
        let rawVig = try container.decodeIfPresent(Double.self, forKey: .vignetteAmount) ?? 0.0
        self.vignetteAmount = min(max(rawVig, -100.0), 100.0)
        let rawDefringe = try container.decodeIfPresent(Double.self, forKey: .defringeStrength) ?? 50.0
        self.defringeStrength = min(max(rawDefringe, 0.0), 100.0)
    }

    public var isDefault: Bool {
        !isProfileCorrectionEnabled &&
        !removeChromaticAberration &&
        abs(distortionAmount) <= 0.001 &&
        abs(vignetteAmount) <= 0.001
    }

    public func value(for parameter: PhotoLensParameter) -> Double {
        switch parameter {
        case .distortion: return distortionAmount
        case .vignetting: return vignetteAmount
        case .defringe: return defringeStrength
        }
    }

    public mutating func setValue(_ value: Double, for parameter: PhotoLensParameter) {
        let range = parameter.range
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        switch parameter {
        case .distortion: distortionAmount = clamped
        case .vignetting: vignetteAmount = clamped
        case .defringe: defringeStrength = clamped
        }
    }

    public mutating func reset() {
        self = .default
    }
}

/// Non-destructive basic grading + crop + rotation + AI mask layers for a photo asset.
public struct PhotoGradeSettings: Codable, Equatable, Hashable, Sendable {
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
    public var crop: NormalizedCropRect
    public var cropAspect: PhotoCropAspectRatio
    /// Clockwise 90-degree increments in `[0, 1, 2, 3]`.
    public var rotationQuarterTurns: Int
    public var masks: [PhotoMaskLayer]
    public var toneCurve: ToneCurveSettings
    public var colorMixer: PhotoColorMixerSettings
    public var pointColor: PhotoPointColorSettings
    public var bloom: Double
    public var grain: Double
    public var isMonochrome: Bool
    public var activePresetID: String?
    public var presetIntensity: Double
    public var lensCorrection: PhotoLensCorrectionSettings
    public var liquify: PhotoLiquifySettings
    public var aiDenoise: PhotoAIDenoiseSettings

    public static let `default` = PhotoGradeSettings()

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
        saturation: Double = 0,
        crop: NormalizedCropRect = .full,
        cropAspect: PhotoCropAspectRatio = .free,
        rotationQuarterTurns: Int = 0,
        masks: [PhotoMaskLayer] = [],
        toneCurve: ToneCurveSettings = .default,
        colorMixer: PhotoColorMixerSettings = .default,
        pointColor: PhotoPointColorSettings = .default,
        bloom: Double = 0.0,
        grain: Double = 0.0,
        isMonochrome: Bool = false,
        activePresetID: String? = nil,
        presetIntensity: Double = 1.0,
        lensCorrection: PhotoLensCorrectionSettings = .default,
        liquify: PhotoLiquifySettings = .default,
        aiDenoise: PhotoAIDenoiseSettings = .default
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
        self.temperature = temperature
        self.tint = tint
        self.texture = texture
        self.clarity = clarity
        self.dehaze = dehaze
        self.vibrance = vibrance
        self.saturation = saturation
        self.crop = crop
        self.cropAspect = cropAspect
        self.rotationQuarterTurns = ((rotationQuarterTurns % 4) + 4) % 4
        self.masks = masks
        self.toneCurve = toneCurve
        self.colorMixer = colorMixer
        self.pointColor = pointColor
        self.bloom = min(max(bloom, 0.0), 100.0)
        self.grain = min(max(grain, 0.0), 100.0)
        self.isMonochrome = isMonochrome
        self.activePresetID = activePresetID
        self.presetIntensity = min(max(presetIntensity, 0.0), 1.0)
        self.lensCorrection = lensCorrection
        self.liquify = liquify
        self.aiDenoise = aiDenoise
    }

    private enum CodingKeys: String, CodingKey {
        case exposure
        case contrast
        case highlights
        case shadows
        case whites
        case blacks
        case temperature
        case tint
        case texture
        case clarity
        case dehaze
        case vibrance
        case saturation
        case crop
        case cropAspect
        case rotationQuarterTurns
        case masks
        case toneCurve
        case colorMixer
        case pointColor
        case bloom
        case grain
        case isMonochrome
        case activePresetID
        case presetIntensity
        case lensCorrection
        case liquify
        case aiDenoise
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = try container.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        self.contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        self.highlights = try container.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        self.shadows = try container.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        self.whites = try container.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        self.blacks = try container.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        self.tint = try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        self.texture = try container.decodeIfPresent(Double.self, forKey: .texture) ?? 0
        self.clarity = try container.decodeIfPresent(Double.self, forKey: .clarity) ?? 0
        self.dehaze = try container.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0
        self.vibrance = try container.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0
        self.saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        self.crop = try container.decodeIfPresent(NormalizedCropRect.self, forKey: .crop) ?? .full
        self.cropAspect = try container.decodeIfPresent(PhotoCropAspectRatio.self, forKey: .cropAspect) ?? .free
        let turns = try container.decodeIfPresent(Int.self, forKey: .rotationQuarterTurns) ?? 0
        self.rotationQuarterTurns = ((turns % 4) + 4) % 4
        self.masks = try container.decodeIfPresent([PhotoMaskLayer].self, forKey: .masks) ?? []
        self.toneCurve = try container.decodeIfPresent(ToneCurveSettings.self, forKey: .toneCurve) ?? .default
        self.colorMixer = try container.decodeIfPresent(PhotoColorMixerSettings.self, forKey: .colorMixer) ?? .default
        self.pointColor = try container.decodeIfPresent(PhotoPointColorSettings.self, forKey: .pointColor) ?? .default
        let rawBloom = try container.decodeIfPresent(Double.self, forKey: .bloom) ?? 0.0
        self.bloom = min(max(rawBloom, 0.0), 100.0)
        let rawGrain = try container.decodeIfPresent(Double.self, forKey: .grain) ?? 0.0
        self.grain = min(max(rawGrain, 0.0), 100.0)
        self.isMonochrome = try container.decodeIfPresent(Bool.self, forKey: .isMonochrome) ?? false
        self.activePresetID = try container.decodeIfPresent(String.self, forKey: .activePresetID)
        let rawIntensity = try container.decodeIfPresent(Double.self, forKey: .presetIntensity) ?? 1.0
        self.presetIntensity = min(max(rawIntensity, 0.0), 1.0)
        self.lensCorrection = try container.decodeIfPresent(PhotoLensCorrectionSettings.self, forKey: .lensCorrection) ?? .default
        self.liquify = try container.decodeIfPresent(PhotoLiquifySettings.self, forKey: .liquify) ?? .default
        self.aiDenoise = try container.decodeIfPresent(PhotoAIDenoiseSettings.self, forKey: .aiDenoise) ?? .default
    }

    public var hasBasicAdjustments: Bool {
        abs(exposure) > 0.001 ||
        abs(contrast) > 0.001 ||
        abs(highlights) > 0.001 ||
        abs(shadows) > 0.001 ||
        abs(whites) > 0.001 ||
        abs(blacks) > 0.001 ||
        abs(temperature) > 0.001 ||
        abs(tint) > 0.001 ||
        abs(texture) > 0.001 ||
        abs(clarity) > 0.001 ||
        abs(dehaze) > 0.001 ||
        abs(vibrance) > 0.001 ||
        abs(saturation) > 0.001
    }

    public var hasCropOrRotation: Bool {
        crop.isCropped || (rotationQuarterTurns % 4) != 0
    }

    public var hasMaskAdjustments: Bool {
        masks.contains { $0.isEnabled && !$0.adjustments.isDefault }
    }

    public var hasToneCurveAdjustments: Bool {
        toneCurve.isEnabled && !toneCurve.isDefault
    }

    public var hasColorMixerAdjustments: Bool {
        colorMixer.isEnabled && !colorMixer.isDefault
    }

    public var hasPointColorAdjustments: Bool {
        pointColor.isEnabled && !pointColor.isDefault
    }

    public var hasAtmosphereAdjustments: Bool {
        bloom > 0.001 || grain > 0.001 || isMonochrome
    }

    public var hasLensCorrectionAdjustments: Bool {
        !lensCorrection.isDefault
    }

    public var hasLiquifyAdjustments: Bool {
        !liquify.isDefault
    }

    public var hasAIDenoiseAdjustments: Bool {
        aiDenoise.hasActiveEffect
    }

    public var isDefault: Bool {
        !hasBasicAdjustments &&
        !hasCropOrRotation &&
        masks.isEmpty &&
        toneCurve.isDefault &&
        colorMixer.isDefault &&
        pointColor.isDefault &&
        !hasAtmosphereAdjustments &&
        !hasLensCorrectionAdjustments &&
        !hasLiquifyAdjustments &&
        !hasAIDenoiseAdjustments
    }

    public var isEdited: Bool {
        !isDefault || activePresetID != nil
    }

    public func value(for parameter: PhotoGradeParameter) -> Double {
        switch parameter {
        case .exposure: return exposure
        case .contrast: return contrast
        case .highlights: return highlights
        case .shadows: return shadows
        case .whites: return whites
        case .blacks: return blacks
        case .temperature: return temperature
        case .tint: return tint
        case .texture: return texture
        case .clarity: return clarity
        case .dehaze: return dehaze
        case .vibrance: return vibrance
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
        case .whites: whites = clamped
        case .blacks: blacks = clamped
        case .temperature: temperature = clamped
        case .tint: tint = clamped
        case .texture: texture = clamped
        case .clarity: clarity = clamped
        case .dehaze: dehaze = clamped
        case .vibrance: vibrance = clamped
        case .saturation: saturation = clamped
        }
    }

    public mutating func resetBasic() {
        exposure = 0
        contrast = 0
        highlights = 0
        shadows = 0
        whites = 0
        blacks = 0
        temperature = 0
        tint = 0
        texture = 0
        clarity = 0
        dehaze = 0
        vibrance = 0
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

    public mutating func resetToneCurve() {
        toneCurve.resetAll()
    }

    public mutating func resetColorMixer() {
        colorMixer.resetAll()
    }

    public mutating func resetPointColor() {
        pointColor.resetAll()
    }

    public mutating func resetColorAndAtmosphere() {
        resetBasic()
        resetToneCurve()
        resetColorMixer()
        resetPointColor()
        bloom = 0.0
        grain = 0.0
        isMonochrome = false
        activePresetID = nil
        presetIntensity = 1.0
    }

    public mutating func resetLensCorrection() {
        lensCorrection.reset()
    }

    public mutating func resetLiquify() {
        liquify.reset()
    }

    public mutating func resetAIDenoise() {
        aiDenoise.reset()
    }

    public mutating func resetAll() {
        resetColorAndAtmosphere()
        resetCrop()
        resetMasks()
        resetLensCorrection()
        resetLiquify()
        resetAIDenoise()
    }
}

// MARK: - Non-Destructive Liquify Settings (Manual Brush + Forward-Compatible Auto Face/Body)

public enum PhotoLiquifyToolKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case push
    case pinch
    case bloat
    case restore

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .push: return "推拉"
        case .pinch: return "收缩"
        case .bloat: return "膨胀"
        case .restore: return "还原"
        }
    }

    public var iconName: String {
        switch self {
        case .push: return "hand.draw"
        case .pinch: return "arrow.down.right.and.arrow.up.left"
        case .bloat: return "arrow.up.left.and.arrow.down.right"
        case .restore: return "eraser"
        }
    }
}

public struct PhotoLiquifyPoint: Codable, Hashable, Sendable {
    /// Normalized `[0, 1]` X coordinate in top-left display space.
    public var x: Double
    /// Normalized `[0, 1]` Y coordinate in top-left display space.
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }
}

public struct PhotoLiquifyStroke: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var tool: PhotoLiquifyToolKind
    public var points: [PhotoLiquifyPoint]
    /// Brush radius normalized to the shorter image dimension (`0.02...0.30`).
    public var radius: Double
    /// Brush intensity (`0.05...1.0`).
    public var strength: Double

    public init(
        id: UUID = UUID(),
        tool: PhotoLiquifyToolKind,
        points: [PhotoLiquifyPoint],
        radius: Double = 0.10,
        strength: Double = 0.55
    ) {
        self.id = id
        self.tool = tool
        self.points = points
        self.radius = min(max(radius, 0.02), 0.30)
        self.strength = min(max(strength, 0.05), 1.0)
    }
}

/// Non-destructive AI Auto Face Liquify parameters bound to Vision-detected facial landmark anchors.
/// All coordinates are normalized `[0, 1]` in top-left display space so preview and full-resolution export match 1:1.
public struct PhotoLiquifyFaceAdjustment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Normalized face bounding box (`x, y, width, height` in top-left display space) for tap selection & focus zoom.
    public var boxX: Double
    public var boxY: Double
    public var boxWidth: Double
    public var boxHeight: Double

    // Facial landmark anchors (top-left normalized `[0, 1]`)
    public var faceCenter: PhotoLiquifyPoint
    public var faceRadius: Double
    public var leftCheek: PhotoLiquifyPoint
    public var rightCheek: PhotoLiquifyPoint
    public var leftJaw: PhotoLiquifyPoint
    public var rightJaw: PhotoLiquifyPoint
    public var chin: PhotoLiquifyPoint
    public var leftEye: PhotoLiquifyPoint
    public var rightEye: PhotoLiquifyPoint
    public var eyeRadius: Double
    public var leftNose: PhotoLiquifyPoint
    public var rightNose: PhotoLiquifyPoint
    public var noseCenter: PhotoLiquifyPoint
    public var noseRadius: Double

    // User-adjustable sliders (`0...100`)
    public var slimFace: Double
    public var jawline: Double
    public var eyeEnlarge: Double
    public var slimNose: Double
    public var smallFace: Double

    public init(
        id: UUID = UUID(),
        boxX: Double,
        boxY: Double,
        boxWidth: Double,
        boxHeight: Double,
        faceCenter: PhotoLiquifyPoint,
        faceRadius: Double,
        leftCheek: PhotoLiquifyPoint,
        rightCheek: PhotoLiquifyPoint,
        leftJaw: PhotoLiquifyPoint,
        rightJaw: PhotoLiquifyPoint,
        chin: PhotoLiquifyPoint,
        leftEye: PhotoLiquifyPoint,
        rightEye: PhotoLiquifyPoint,
        eyeRadius: Double,
        leftNose: PhotoLiquifyPoint,
        rightNose: PhotoLiquifyPoint,
        noseCenter: PhotoLiquifyPoint,
        noseRadius: Double,
        slimFace: Double = 0,
        jawline: Double = 0,
        eyeEnlarge: Double = 0,
        slimNose: Double = 0,
        smallFace: Double = 0
    ) {
        self.id = id
        self.boxX = boxX
        self.boxY = boxY
        self.boxWidth = boxWidth
        self.boxHeight = boxHeight
        self.faceCenter = faceCenter
        self.faceRadius = max(0.01, faceRadius)
        self.leftCheek = leftCheek
        self.rightCheek = rightCheek
        self.leftJaw = leftJaw
        self.rightJaw = rightJaw
        self.chin = chin
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.eyeRadius = max(0.005, eyeRadius)
        self.leftNose = leftNose
        self.rightNose = rightNose
        self.noseCenter = noseCenter
        self.noseRadius = max(0.005, noseRadius)
        self.slimFace = min(max(slimFace, 0), 100)
        self.jawline = min(max(jawline, 0), 100)
        self.eyeEnlarge = min(max(eyeEnlarge, 0), 100)
        self.slimNose = min(max(slimNose, 0), 100)
        self.smallFace = min(max(smallFace, 0), 100)
    }

    public var isDefault: Bool {
        slimFace <= 0.01 &&
        jawline <= 0.01 &&
        eyeEnlarge <= 0.01 &&
        slimNose <= 0.01 &&
        smallFace <= 0.01
    }

    public mutating func resetSliders() {
        slimFace = 0
        jawline = 0
        eyeEnlarge = 0
        slimNose = 0
        smallFace = 0
    }
}

/// Non-destructive AI Auto Body Liquify parameters bound to Vision-detected human body pose joints.
/// All coordinates are normalized `[0, 1]` in top-left display space so preview and full-resolution export match 1:1.
public struct PhotoLiquifyBodyAdjustment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Normalized body bounding box (`x, y, width, height` in top-left display space) for tap selection & focus zoom.
    public var boxX: Double
    public var boxY: Double
    public var boxWidth: Double
    public var boxHeight: Double

    // Body pose anchors (top-left normalized `[0, 1]`)
    public var headCenter: PhotoLiquifyPoint
    public var headRadius: Double
    public var torsoCenter: PhotoLiquifyPoint
    public var torsoWidth: Double
    public var leftWaist: PhotoLiquifyPoint
    public var rightWaist: PhotoLiquifyPoint

    public var hasLegs: Bool
    public var hipY: Double
    public var ankleY: Double
    /// Exact 2D leg bone endpoints (top-left normalized `[0, 1]`) for bone-aligned capsule slimming
    /// across standing, seated, crossed, and angled poses.
    public var leftHip: PhotoLiquifyPoint?
    public var rightHip: PhotoLiquifyPoint?
    public var leftKnee: PhotoLiquifyPoint?
    public var rightKnee: PhotoLiquifyPoint?
    public var leftAnkle: PhotoLiquifyPoint?
    public var rightAnkle: PhotoLiquifyPoint?
    public var leftThighOuter: PhotoLiquifyPoint
    public var rightThighOuter: PhotoLiquifyPoint
    public var leftThighCenter: PhotoLiquifyPoint
    public var rightThighCenter: PhotoLiquifyPoint
    public var leftCalfOuter: PhotoLiquifyPoint
    public var rightCalfOuter: PhotoLiquifyPoint
    public var leftCalfCenter: PhotoLiquifyPoint
    public var rightCalfCenter: PhotoLiquifyPoint
    public var legRadius: Double

    // User-adjustable sliders (`0...100`)
    public var slimWaist: Double
    public var slimLegs: Double
    public var elongateLegs: Double
    public var smallHead: Double

    public init(
        id: UUID = UUID(),
        boxX: Double,
        boxY: Double,
        boxWidth: Double,
        boxHeight: Double,
        headCenter: PhotoLiquifyPoint,
        headRadius: Double,
        torsoCenter: PhotoLiquifyPoint,
        torsoWidth: Double,
        leftWaist: PhotoLiquifyPoint,
        rightWaist: PhotoLiquifyPoint,
        hasLegs: Bool,
        hipY: Double,
        ankleY: Double,
        leftHip: PhotoLiquifyPoint? = nil,
        rightHip: PhotoLiquifyPoint? = nil,
        leftKnee: PhotoLiquifyPoint? = nil,
        rightKnee: PhotoLiquifyPoint? = nil,
        leftAnkle: PhotoLiquifyPoint? = nil,
        rightAnkle: PhotoLiquifyPoint? = nil,
        leftThighOuter: PhotoLiquifyPoint,
        rightThighOuter: PhotoLiquifyPoint,
        leftThighCenter: PhotoLiquifyPoint,
        rightThighCenter: PhotoLiquifyPoint,
        leftCalfOuter: PhotoLiquifyPoint,
        rightCalfOuter: PhotoLiquifyPoint,
        leftCalfCenter: PhotoLiquifyPoint,
        rightCalfCenter: PhotoLiquifyPoint,
        legRadius: Double,
        slimWaist: Double = 0,
        slimLegs: Double = 0,
        elongateLegs: Double = 0,
        smallHead: Double = 0
    ) {
        self.id = id
        self.boxX = boxX
        self.boxY = boxY
        self.boxWidth = boxWidth
        self.boxHeight = boxHeight
        self.headCenter = headCenter
        self.headRadius = max(0.015, headRadius)
        self.torsoCenter = torsoCenter
        self.torsoWidth = max(0.02, torsoWidth)
        self.leftWaist = leftWaist
        self.rightWaist = rightWaist
        self.hasLegs = hasLegs
        self.hipY = min(max(hipY, 0.0), 1.0)
        self.ankleY = min(max(ankleY, 0.0), 1.0)
        self.leftHip = leftHip
        self.rightHip = rightHip
        self.leftKnee = leftKnee
        self.rightKnee = rightKnee
        self.leftAnkle = leftAnkle
        self.rightAnkle = rightAnkle
        self.leftThighOuter = leftThighOuter
        self.rightThighOuter = rightThighOuter
        self.leftThighCenter = leftThighCenter
        self.rightThighCenter = rightThighCenter
        self.leftCalfOuter = leftCalfOuter
        self.rightCalfOuter = rightCalfOuter
        self.leftCalfCenter = leftCalfCenter
        self.rightCalfCenter = rightCalfCenter
        self.legRadius = max(0.012, legRadius)
        self.slimWaist = min(max(slimWaist, 0), 100)
        self.slimLegs = min(max(slimLegs, 0), 100)
        self.elongateLegs = min(max(elongateLegs, 0), 100)
        self.smallHead = min(max(smallHead, 0), 100)
    }

    public var isDefault: Bool {
        slimWaist <= 0.01 &&
        slimLegs <= 0.01 &&
        elongateLegs <= 0.01 &&
        smallHead <= 0.01
    }

    public mutating func resetSliders() {
        slimWaist = 0
        slimLegs = 0
        elongateLegs = 0
        smallHead = 0
    }
}

public struct PhotoLiquifySettings: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var strokes: [PhotoLiquifyStroke]
    public var faceAdjustments: [PhotoLiquifyFaceAdjustment]
    public var bodyAdjustments: [PhotoLiquifyBodyAdjustment]
    /// When true, dampens warp displacements outside a soft person segmentation mask to keep background straight lines intact.
    public var protectBackground: Bool

    public static let `default` = PhotoLiquifySettings()

    public init(
        isEnabled: Bool = true,
        strokes: [PhotoLiquifyStroke] = [],
        faceAdjustments: [PhotoLiquifyFaceAdjustment] = [],
        bodyAdjustments: [PhotoLiquifyBodyAdjustment] = [],
        protectBackground: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.strokes = strokes
        self.faceAdjustments = faceAdjustments
        self.bodyAdjustments = bodyAdjustments
        self.protectBackground = protectBackground
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case strokes
        case faceAdjustments
        case bodyAdjustments
        case protectBackground
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.strokes = try container.decodeIfPresent([PhotoLiquifyStroke].self, forKey: .strokes) ?? []
        self.faceAdjustments = try container.decodeIfPresent([PhotoLiquifyFaceAdjustment].self, forKey: .faceAdjustments) ?? []
        self.bodyAdjustments = try container.decodeIfPresent([PhotoLiquifyBodyAdjustment].self, forKey: .bodyAdjustments) ?? []
        self.protectBackground = try container.decodeIfPresent(Bool.self, forKey: .protectBackground) ?? false
    }

    public var hasActiveFaceAdjustments: Bool {
        faceAdjustments.contains { !$0.isDefault }
    }

    public var hasActiveBodyAdjustments: Bool {
        bodyAdjustments.contains { !$0.isDefault }
    }

    public var isDefault: Bool {
        !isEnabled || (strokes.isEmpty && !hasActiveFaceAdjustments && !hasActiveBodyAdjustments)
    }

    public mutating func reset() {
        strokes.removeAll()
        for idx in faceAdjustments.indices {
            faceAdjustments[idx].resetSliders()
        }
        for idx in bodyAdjustments.indices {
            bodyAdjustments[idx].resetSliders()
        }
        isEnabled = true
    }
}

/// Output image container formats supported by Photo Export.
public enum PhotoExportFormat: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case jpeg
    case heic
    case png

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .png: return "PNG"
        }
    }

    public var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .png: return "PNG (无损)"
        }
    }

    public var supportsCompressionQuality: Bool {
        self != .png
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .png: return "png"
        }
    }

    public var subtitle: String {
        switch self {
        case .jpeg: return "通用分享与微信/相册最佳兼容"
        case .heic: return "高画质、体积更小、原生支持 Display P3"
        case .png: return "无损静态图像，保留完整细节但文件较大"
        }
    }
}
