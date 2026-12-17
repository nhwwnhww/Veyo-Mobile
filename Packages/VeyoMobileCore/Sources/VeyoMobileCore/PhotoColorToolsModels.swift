import Foundation

/// Secondary grading sub-tabs inside Photo Develop's `调色` panel.
public enum PhotoGradeSubTab: String, CaseIterable, Identifiable, Sendable {
    case basic
    case curve
    case mixer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .basic: return "基础"
        case .curve: return "曲线"
        case .mixer: return "混色器"
        }
    }
}

// MARK: - Tone Curve Models

public enum ToneCurveChannel: String, CaseIterable, Identifiable, Codable, Sendable {
    case rgb
    case red
    case green
    case blue

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rgb: return "RGB"
        case .red: return "红"
        case .green: return "绿"
        case .blue: return "蓝"
        }
    }
}

public struct ToneCurvePoint: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var x: Double
    public var y: Double

    public init(id: UUID = UUID(), x: Double, y: Double) {
        self.id = id
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }

    private enum CodingKeys: String, CodingKey {
        case id, x, y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let rawX = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0.0
        let rawY = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0.0
        self.x = min(max(rawX, 0.0), 1.0)
        self.y = min(max(rawY, 0.0), 1.0)
    }
}

public enum ToneCurvePreset: String, CaseIterable, Identifiable, Sendable {
    case linear
    case mediumContrast
    case strongContrast

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .linear: return "线性"
        case .mediumContrast: return "中等对比度"
        case .strongContrast: return "强对比度"
        }
    }

    public func points() -> [ToneCurvePoint] {
        switch self {
        case .linear:
            return [
                ToneCurvePoint(x: 0.0, y: 0.0),
                ToneCurvePoint(x: 1.0, y: 1.0)
            ]
        case .mediumContrast:
            return [
                ToneCurvePoint(x: 0.0, y: 0.0),
                ToneCurvePoint(x: 0.25, y: 0.21),
                ToneCurvePoint(x: 0.50, y: 0.50),
                ToneCurvePoint(x: 0.75, y: 0.79),
                ToneCurvePoint(x: 1.0, y: 1.0)
            ]
        case .strongContrast:
            return [
                ToneCurvePoint(x: 0.0, y: 0.0),
                ToneCurvePoint(x: 0.25, y: 0.16),
                ToneCurvePoint(x: 0.50, y: 0.50),
                ToneCurvePoint(x: 0.75, y: 0.84),
                ToneCurvePoint(x: 1.0, y: 1.0)
            ]
        }
    }
}

/// Parametric & spline Tone Curve settings across RGB + R/G/B channels with saturation refinement.
public struct ToneCurveSettings: Codable, Equatable, Hashable, Sendable {
    public var rgb: [ToneCurvePoint]
    public var red: [ToneCurvePoint]
    public var green: [ToneCurvePoint]
    public var blue: [ToneCurvePoint]
    /// 0...100 compensation to avoid oversaturation when increasing contrast.
    public var refineSaturation: Double
    public var isEnabled: Bool

    public static let defaultPoints: [ToneCurvePoint] = [
        ToneCurvePoint(x: 0.0, y: 0.0),
        ToneCurvePoint(x: 1.0, y: 1.0)
    ]

    public static let `default` = ToneCurveSettings()

    public init(
        rgb: [ToneCurvePoint] = ToneCurveSettings.defaultPoints,
        red: [ToneCurvePoint] = ToneCurveSettings.defaultPoints,
        green: [ToneCurvePoint] = ToneCurveSettings.defaultPoints,
        blue: [ToneCurvePoint] = ToneCurveSettings.defaultPoints,
        refineSaturation: Double = 0.0,
        isEnabled: Bool = true
    ) {
        self.rgb = Self.sanitized(rgb)
        self.red = Self.sanitized(red)
        self.green = Self.sanitized(green)
        self.blue = Self.sanitized(blue)
        self.refineSaturation = min(max(refineSaturation, 0.0), 100.0)
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case rgb, red, green, blue, refineSaturation, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rgb = Self.sanitized(try container.decodeIfPresent([ToneCurvePoint].self, forKey: .rgb) ?? Self.defaultPoints)
        self.red = Self.sanitized(try container.decodeIfPresent([ToneCurvePoint].self, forKey: .red) ?? Self.defaultPoints)
        self.green = Self.sanitized(try container.decodeIfPresent([ToneCurvePoint].self, forKey: .green) ?? Self.defaultPoints)
        self.blue = Self.sanitized(try container.decodeIfPresent([ToneCurvePoint].self, forKey: .blue) ?? Self.defaultPoints)
        let refSat = try container.decodeIfPresent(Double.self, forKey: .refineSaturation) ?? 0.0
        self.refineSaturation = min(max(refSat, 0.0), 100.0)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public var isDefault: Bool {
        !isChannelModified(.rgb) &&
        !isChannelModified(.red) &&
        !isChannelModified(.green) &&
        !isChannelModified(.blue) &&
        abs(refineSaturation) <= 0.001
    }

    public func isChannelModified(_ channel: ToneCurveChannel) -> Bool {
        let pts = points(for: channel)
        if pts.count != 2 { return true }
        return abs(pts[0].x) > 0.002 || abs(pts[0].y) > 0.002 ||
               abs(pts[1].x - 1.0) > 0.002 || abs(pts[1].y - 1.0) > 0.002
    }

    public func points(for channel: ToneCurveChannel) -> [ToneCurvePoint] {
        switch channel {
        case .rgb: return rgb
        case .red: return red
        case .green: return green
        case .blue: return blue
        }
    }

    public mutating func setPoints(_ newPoints: [ToneCurvePoint], for channel: ToneCurveChannel) {
        let sorted = Self.sanitized(newPoints)
        switch channel {
        case .rgb: rgb = sorted
        case .red: red = sorted
        case .green: green = sorted
        case .blue: blue = sorted
        }
    }

    public mutating func applyPreset(_ preset: ToneCurvePreset) {
        rgb = Self.sanitized(preset.points())
        if preset == .linear {
            red = Self.sanitized(ToneCurvePreset.linear.points())
            green = Self.sanitized(ToneCurvePreset.linear.points())
            blue = Self.sanitized(ToneCurvePreset.linear.points())
        }
    }

    public mutating func reset(channel: ToneCurveChannel) {
        setPoints(ToneCurvePreset.linear.points(), for: channel)
        if channel == .rgb {
            refineSaturation = 0.0
        }
    }

    public mutating func resetAll() {
        rgb = Self.sanitized(ToneCurvePreset.linear.points())
        red = Self.sanitized(ToneCurvePreset.linear.points())
        green = Self.sanitized(ToneCurvePreset.linear.points())
        blue = Self.sanitized(ToneCurvePreset.linear.points())
        refineSaturation = 0.0
    }

    private static func sanitized(_ pts: [ToneCurvePoint]) -> [ToneCurvePoint] {
        let sorted = pts.sorted { $0.x < $1.x }
        guard sorted.count >= 2 else {
            return [ToneCurvePoint(x: 0.0, y: 0.0), ToneCurvePoint(x: 1.0, y: 1.0)]
        }
        return sorted
    }
}

// MARK: - 8-Color HSL Color Mixer Models

public enum HSLColorBand: String, CaseIterable, Identifiable, Codable, Sendable {
    case red
    case orange
    case yellow
    case green
    case aqua
    case blue
    case purple
    case magenta

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .red: return "红"
        case .orange: return "橙"
        case .yellow: return "黄"
        case .green: return "绿"
        case .aqua: return "浅绿"
        case .blue: return "蓝"
        case .purple: return "紫"
        case .magenta: return "洋红"
        }
    }

    public var hueCenterDegrees: Double {
        switch self {
        case .red: return 0.0
        case .orange: return 30.0
        case .yellow: return 60.0
        case .green: return 120.0
        case .aqua: return 180.0
        case .blue: return 240.0
        case .purple: return 275.0
        case .magenta: return 315.0
        }
    }

    public var swatchRGB: (r: Double, g: Double, b: Double) {
        switch self {
        case .red: return (0.94, 0.27, 0.25)
        case .orange: return (0.96, 0.56, 0.20)
        case .yellow: return (0.95, 0.82, 0.22)
        case .green: return (0.30, 0.78, 0.36)
        case .aqua: return (0.20, 0.82, 0.76)
        case .blue: return (0.24, 0.55, 0.96)
        case .purple: return (0.62, 0.38, 0.94)
        case .magenta: return (0.90, 0.30, 0.68)
        }
    }
}

public struct HSLBandAdjustment: Codable, Equatable, Hashable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double

    public static let zero = HSLBandAdjustment()

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = min(max(hue, -100.0), 100.0)
        self.saturation = min(max(saturation, -100.0), 100.0)
        self.luminance = min(max(luminance, -100.0), 100.0)
    }

    private enum CodingKeys: String, CodingKey {
        case hue, saturation, luminance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hue = min(max(try container.decodeIfPresent(Double.self, forKey: .hue) ?? 0, -100.0), 100.0)
        self.saturation = min(max(try container.decodeIfPresent(Double.self, forKey: .saturation) ?? 0, -100.0), 100.0)
        self.luminance = min(max(try container.decodeIfPresent(Double.self, forKey: .luminance) ?? 0, -100.0), 100.0)
    }

    public var isDefault: Bool {
        abs(hue) <= 0.001 && abs(saturation) <= 0.001 && abs(luminance) <= 0.001
    }
}

public struct PhotoColorMixerSettings: Codable, Equatable, Hashable, Sendable {
    public var red: HSLBandAdjustment
    public var orange: HSLBandAdjustment
    public var yellow: HSLBandAdjustment
    public var green: HSLBandAdjustment
    public var aqua: HSLBandAdjustment
    public var blue: HSLBandAdjustment
    public var purple: HSLBandAdjustment
    public var magenta: HSLBandAdjustment
    public var isEnabled: Bool

    public static let `default` = PhotoColorMixerSettings()

    public init(
        red: HSLBandAdjustment = .zero,
        orange: HSLBandAdjustment = .zero,
        yellow: HSLBandAdjustment = .zero,
        green: HSLBandAdjustment = .zero,
        aqua: HSLBandAdjustment = .zero,
        blue: HSLBandAdjustment = .zero,
        purple: HSLBandAdjustment = .zero,
        magenta: HSLBandAdjustment = .zero,
        isEnabled: Bool = true
    ) {
        self.red = red
        self.orange = orange
        self.yellow = yellow
        self.green = green
        self.aqua = aqua
        self.blue = blue
        self.purple = purple
        self.magenta = magenta
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case red, orange, yellow, green, aqua, blue, purple, magenta, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.red = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .red) ?? .zero
        self.orange = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .orange) ?? .zero
        self.yellow = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .yellow) ?? .zero
        self.green = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .green) ?? .zero
        self.aqua = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .aqua) ?? .zero
        self.blue = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .blue) ?? .zero
        self.purple = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .purple) ?? .zero
        self.magenta = try container.decodeIfPresent(HSLBandAdjustment.self, forKey: .magenta) ?? .zero
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public subscript(band: HSLColorBand) -> HSLBandAdjustment {
        get {
            switch band {
            case .red: return red
            case .orange: return orange
            case .yellow: return yellow
            case .green: return green
            case .aqua: return aqua
            case .blue: return blue
            case .purple: return purple
            case .magenta: return magenta
            }
        }
        set {
            switch band {
            case .red: red = newValue
            case .orange: orange = newValue
            case .yellow: yellow = newValue
            case .green: green = newValue
            case .aqua: aqua = newValue
            case .blue: blue = newValue
            case .purple: purple = newValue
            case .magenta: magenta = newValue
            }
        }
    }

    public func hasAdjustment(for band: HSLColorBand) -> Bool {
        !self[band].isDefault
    }

    public var isDefault: Bool {
        HSLColorBand.allCases.allSatisfy { self[$0].isDefault }
    }

    public mutating func reset(band: HSLColorBand) {
        self[band] = .zero
    }

    public mutating func resetAll() {
        for band in HSLColorBand.allCases {
            self[band] = .zero
        }
    }
}

// MARK: - Point Color Models

public struct PhotoHSLColor: Codable, Equatable, Hashable, Sendable {
    public var h: Double // 0...360
    public var s: Double // 0...1
    public var l: Double // 0...1

    public init(h: Double, s: Double, l: Double) {
        let wrappedH = h.truncatingRemainder(dividingBy: 360.0)
        self.h = wrappedH < 0 ? wrappedH + 360.0 : wrappedH
        self.s = min(max(s, 0.0), 1.0)
        self.l = min(max(l, 0.0), 1.0)
    }

    public init(r: Double, g: Double, b: Double) {
        let rc = min(max(r, 0.0), 1.0)
        let gc = min(max(g, 0.0), 1.0)
        let bc = min(max(b, 0.0), 1.0)
        let maxV = max(rc, max(gc, bc))
        let minV = min(rc, min(gc, bc))
        let delta = maxV - minV
        let lVal = (maxV + minV) * 0.5

        var hVal = 0.0
        var sVal = 0.0
        if delta > 1e-6 {
            sVal = lVal < 0.5 ? (delta / max(maxV + minV, 1e-6)) : (delta / max(2.0 - maxV - minV, 1e-6))
            if maxV == rc {
                hVal = ((gc - bc) / delta).truncatingRemainder(dividingBy: 6.0)
                if hVal < 0 { hVal += 6.0 }
            } else if maxV == gc {
                hVal = ((bc - rc) / delta) + 2.0
            } else {
                hVal = ((rc - gc) / delta) + 4.0
            }
            hVal *= 60.0
            if hVal < 0 { hVal += 360.0 }
        }
        self.init(h: hVal, s: sVal, l: lVal)
    }

    private enum CodingKeys: String, CodingKey {
        case h, s, l
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawH = try container.decodeIfPresent(Double.self, forKey: .h) ?? 0
        let rawS = try container.decodeIfPresent(Double.self, forKey: .s) ?? 0
        let rawL = try container.decodeIfPresent(Double.self, forKey: .l) ?? 0.5
        self.init(h: rawH, s: rawS, l: rawL)
    }

    public func toRGB() -> (r: Double, g: Double, b: Double) {
        if s <= 1e-6 {
            return (l, l, l)
        }
        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let hp = h / 60.0
        let x = c * (1.0 - abs(hp.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let (r1, g1, b1): (Double, Double, Double)
        switch hp {
        case 0..<1: (r1, g1, b1) = (c, x, 0)
        case 1..<2: (r1, g1, b1) = (x, c, 0)
        case 2..<3: (r1, g1, b1) = (0, c, x)
        case 3..<4: (r1, g1, b1) = (0, x, c)
        case 4..<5: (r1, g1, b1) = (x, 0, c)
        default:    (r1, g1, b1) = (c, 0, x)
        }
        let m = l - c * 0.5
        return (min(max(r1 + m, 0), 1), min(max(g1 + m, 0), 1), min(max(b1 + m, 0), 1))
    }
}

public struct PhotoPointColorSwatch: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var sampledColorHSL: PhotoHSLColor
    public var hueShift: Double
    public var saturationShift: Double
    public var luminanceShift: Double
    public var range: Double

    public init(
        id: UUID = UUID(),
        sampledColorHSL: PhotoHSLColor,
        hueShift: Double = 0,
        saturationShift: Double = 0,
        luminanceShift: Double = 0,
        range: Double = 50
    ) {
        self.id = id
        self.sampledColorHSL = sampledColorHSL
        self.hueShift = min(max(hueShift, -100.0), 100.0)
        self.saturationShift = min(max(saturationShift, -100.0), 100.0)
        self.luminanceShift = min(max(luminanceShift, -100.0), 100.0)
        self.range = min(max(range, 0.0), 100.0)
    }

    private enum CodingKeys: String, CodingKey {
        case id, sampledColorHSL, hueShift, saturationShift, luminanceShift, range
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.sampledColorHSL = try container.decodeIfPresent(PhotoHSLColor.self, forKey: .sampledColorHSL)
            ?? PhotoHSLColor(h: 0, s: 0.5, l: 0.5)
        self.hueShift = min(max(try container.decodeIfPresent(Double.self, forKey: .hueShift) ?? 0, -100.0), 100.0)
        self.saturationShift = min(max(try container.decodeIfPresent(Double.self, forKey: .saturationShift) ?? 0, -100.0), 100.0)
        self.luminanceShift = min(max(try container.decodeIfPresent(Double.self, forKey: .luminanceShift) ?? 0, -100.0), 100.0)
        self.range = min(max(try container.decodeIfPresent(Double.self, forKey: .range) ?? 50, 0.0), 100.0)
    }

    public var isDefault: Bool {
        abs(hueShift) <= 0.001 &&
        abs(saturationShift) <= 0.001 &&
        abs(luminanceShift) <= 0.001
    }
}

public struct PhotoPointColorSettings: Codable, Equatable, Hashable, Sendable {
    public static let maxSwatches = 8

    public var swatches: [PhotoPointColorSwatch]
    public var isEnabled: Bool

    public static let `default` = PhotoPointColorSettings()

    public init(swatches: [PhotoPointColorSwatch] = [], isEnabled: Bool = true) {
        self.swatches = Array(swatches.prefix(Self.maxSwatches))
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case swatches, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent([PhotoPointColorSwatch].self, forKey: .swatches) ?? []
        self.swatches = Array(raw.prefix(Self.maxSwatches))
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public var isDefault: Bool {
        swatches.isEmpty || swatches.allSatisfy(\.isDefault)
    }

    public mutating func resetAll() {
        swatches.removeAll()
    }
}
