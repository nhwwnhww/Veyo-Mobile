import Foundation

// MARK: - Video Grade Sub-Tabs

/// Sub-tabs inside the Video "调色" (Grade) deck, adding GPU atmosphere effects alongside basic/curve/mixer.
public enum VideoGradeSubTab: String, CaseIterable, Identifiable, Sendable {
    case basic
    case curve
    case mixer
    case effects

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .basic: return "基础"
        case .curve: return "曲线"
        case .mixer: return "混色器"
        case .effects: return "特效"
        }
    }
}

// MARK: - Modern Film Look Presets (macOS Parity + Mobile Expanded)

public enum VideoFilmLookCategory: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case film
    case portrait
    case cinema
    case editorial
    case mono
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .film: return "胶片"
        case .portrait: return "日系人像"
        case .cinema: return "电影"
        case .editorial: return "日常"
        case .mono: return "黑白"
        case .custom: return "我的预设"
        }
    }
}

/// Parametric modern film look preset (mirrors macOS `VideoLookPreset` in `VideoLookPresetStore.swift`).
/// Uses clean basic adjustments, RGB/Luma tone curves, 8-band HSL color mixer, and atmosphere effects
/// without stacking a secondary 3D LUT.
public struct VideoFilmLookPreset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let category: VideoFilmLookCategory
    public let summary: String
    public let swatchHexes: [String]
    public let basic: BasicGradeSettings
    public let toneCurve: ToneCurveSettings
    public let colorMixer: PhotoColorMixerSettings
    public let effects: VideoEffectsSettings
    public let isBuiltIn: Bool

    public init(
        id: UUID,
        name: String,
        category: VideoFilmLookCategory,
        summary: String,
        swatchHexes: [String],
        basic: BasicGradeSettings,
        toneCurve: ToneCurveSettings,
        colorMixer: PhotoColorMixerSettings,
        effects: VideoEffectsSettings = .default,
        isBuiltIn: Bool = true
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.summary = summary
        self.swatchHexes = swatchHexes
        self.basic = basic
        self.toneCurve = toneCurve
        self.colorMixer = colorMixer
        self.effects = effects
        self.isBuiltIn = isBuiltIn
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case category
        case summary
        case swatchHexes
        case basic
        case toneCurve
        case colorMixer
        case effects
        case isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.category = try container.decodeIfPresent(VideoFilmLookCategory.self, forKey: .category) ?? .custom
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.swatchHexes = try container.decodeIfPresent([String].self, forKey: .swatchHexes) ?? ["#24262A", "#8F96A3", "#E8E6E1"]
        self.basic = try container.decodeIfPresent(BasicGradeSettings.self, forKey: .basic) ?? .default
        self.toneCurve = try container.decodeIfPresent(ToneCurveSettings.self, forKey: .toneCurve) ?? .default
        self.colorMixer = try container.decodeIfPresent(PhotoColorMixerSettings.self, forKey: .colorMixer) ?? .default
        self.effects = try container.decodeIfPresent(VideoEffectsSettings.self, forKey: .effects) ?? .default
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? true
    }

    /// Applies this modern film look onto an existing video grade configuration.
    /// - Preserves `inputProfile`, `toneMapping`, `trimRange`, and `pointColor`.
    /// - Clears `lookPresetID` to avoid double LUT stacking.
    /// - When `preserveBalance == true`, keeps the user's `exposure`, `temperature`, and `tint`.
    /// - Linearly scales basic deltas, tone curve points (toward `y = x`), HSL bands, and effects by `intensity`.
    public func apply(
        to existing: MobileGradeConfiguration,
        intensity: Double = 1.0,
        preserveBalance: Bool = true
    ) -> MobileGradeConfiguration {
        let t = min(max(intensity, 0.0), 1.0)
        var out = existing

        var nextBasic = existing.basic
        if !preserveBalance {
            nextBasic.exposure = basic.exposure * t
            nextBasic.temperature = basic.temperature * t
            nextBasic.tint = basic.tint * t
        }
        nextBasic.contrast = basic.contrast * t
        nextBasic.highlights = basic.highlights * t
        nextBasic.shadows = basic.shadows * t
        nextBasic.whites = basic.whites * t
        nextBasic.blacks = basic.blacks * t
        nextBasic.texture = basic.texture * t
        nextBasic.clarity = basic.clarity * t
        nextBasic.dehaze = basic.dehaze * t
        nextBasic.vibrance = basic.vibrance * t
        nextBasic.saturation = basic.saturation * t
        out.basic = nextBasic

        out.toneCurve = Self.scaleCurve(toneCurve, intensity: t)
        out.colorMixer = Self.scaleMixer(colorMixer, intensity: t)
        out.effects = VideoEffectsSettings(
            bloom: effects.bloom * t,
            grain: effects.grain * t,
            vignette: effects.vignette * t
        )
        return out
    }

    private static func scaleCurve(_ curve: ToneCurveSettings, intensity t: Double) -> ToneCurveSettings {
        guard t > 1e-4 else { return .default }
        func scalePoints(_ pts: [ToneCurvePoint]) -> [ToneCurvePoint] {
            pts.map { pt in
                let blendedY = pt.x + (pt.y - pt.x) * t
                return ToneCurvePoint(x: pt.x, y: min(max(blendedY, 0.0), 1.0))
            }
        }
        return ToneCurveSettings(
            rgb: scalePoints(curve.rgb),
            red: scalePoints(curve.red),
            green: scalePoints(curve.green),
            blue: scalePoints(curve.blue),
            refineSaturation: curve.refineSaturation * t,
            isEnabled: curve.isEnabled
        )
    }

    private static func scaleMixer(_ mixer: PhotoColorMixerSettings, intensity t: Double) -> PhotoColorMixerSettings {
        guard t > 1e-4 else { return .default }
        func scaleBand(_ band: HSLBandAdjustment) -> HSLBandAdjustment {
            HSLBandAdjustment(
                hue: band.hue * t,
                saturation: band.saturation * t,
                luminance: band.luminance * t
            )
        }
        return PhotoColorMixerSettings(
            red: scaleBand(mixer.red),
            orange: scaleBand(mixer.orange),
            yellow: scaleBand(mixer.yellow),
            green: scaleBand(mixer.green),
            aqua: scaleBand(mixer.aqua),
            blue: scaleBand(mixer.blue),
            purple: scaleBand(mixer.purple),
            magenta: scaleBand(mixer.magenta),
            isEnabled: mixer.isEnabled
        )
    }

    // MARK: - 12 Built-in Video Creative Filters (macOS Parity + Photo/Cinema Favorites)

    public static let kodak2383ID = UUID(uuidString: "A0100001-0000-4000-8000-000000000101")!
    public static let fujiEternaID = UUID(uuidString: "A0100001-0000-4000-8000-000000000102")!
    public static let classicStreetID = UUID(uuidString: "A0100001-0000-4000-8000-000000000103")!
    public static let night800TID = UUID(uuidString: "A0100001-0000-4000-8000-000000000104")!
    public static let naturalEditorialID = UUID(uuidString: "A0100001-0000-4000-8000-000000000105")!
    public static let silverMonoID = UUID(uuidString: "A0100001-0000-4000-8000-000000000106")!
    public static let pro400hID = UUID(uuidString: "A0100001-0000-4000-8000-000000000107")!
    public static let classicNegID = UUID(uuidString: "A0100001-0000-4000-8000-000000000108")!
    public static let portra400ID = UUID(uuidString: "A0100001-0000-4000-8000-000000000109")!
    public static let nostalgicNegID = UUID(uuidString: "A0100001-0000-4000-8000-000000000110")!
    public static let dreamyMistID = UUID(uuidString: "A0100001-0000-4000-8000-000000000111")!
    public static let tealOrangeID = UUID(uuidString: "A0100001-0000-4000-8000-000000000112")!

    public static let builtInPresets: [VideoFilmLookPreset] = [
        // 1. Kodak 2383 Print — classic warm highlight / cool-teal shadow cinema print
        VideoFilmLookPreset(
            id: kodak2383ID,
            name: "Kodak 2383 Print",
            category: .film,
            summary: "经典电影印片质感，高光温润奶油感，暗部深邃微青",
            swatchHexes: ["#14262E", "#C89568", "#F2E2C4"],
            basic: BasicGradeSettings(
                contrast: 16,
                highlights: -14,
                shadows: -4,
                saturation: 4
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.015),
                    ToneCurvePoint(x: 0.25, y: 0.22),
                    ToneCurvePoint(x: 0.50, y: 0.505),
                    ToneCurvePoint(x: 0.78, y: 0.80),
                    ToneCurvePoint(x: 1.0, y: 0.965)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.22, y: 0.205),
                    ToneCurvePoint(x: 0.72, y: 0.745),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.025),
                    ToneCurvePoint(x: 0.25, y: 0.27),
                    ToneCurvePoint(x: 0.75, y: 0.72),
                    ToneCurvePoint(x: 1.0, y: 0.955)
                ],
                refineSaturation: 18
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 4, saturation: 8, luminance: -6),
                orange: HSLBandAdjustment(hue: -2, saturation: -4, luminance: 4),
                yellow: HSLBandAdjustment(hue: -12, saturation: -14, luminance: -4),
                green: HSLBandAdjustment(hue: 16, saturation: -24, luminance: -12),
                aqua: HSLBandAdjustment(hue: -8, saturation: -10, luminance: -6),
                blue: HSLBandAdjustment(hue: -10, saturation: 6, luminance: -10)
            )
        ),

        // 2. Fuji Eterna — soft highlight roll-off, lifted shadows, calm emerald-teal greens
        VideoFilmLookPreset(
            id: fujiEternaID,
            name: "Fuji Eterna",
            category: .film,
            summary: "柔和动态范围与淡雅青绿调，极适合人像与柔和自然光",
            swatchHexes: ["#1E2B2A", "#8FA89B", "#EAE6DC"],
            basic: BasicGradeSettings(
                contrast: -6,
                highlights: -18,
                shadows: 14,
                saturation: -8
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.03),
                    ToneCurvePoint(x: 0.25, y: 0.275),
                    ToneCurvePoint(x: 0.55, y: 0.555),
                    ToneCurvePoint(x: 0.82, y: 0.805),
                    ToneCurvePoint(x: 1.0, y: 0.95)
                ],
                green: [
                    ToneCurvePoint(x: 0.0, y: 0.015),
                    ToneCurvePoint(x: 0.30, y: 0.315),
                    ToneCurvePoint(x: 0.78, y: 0.775),
                    ToneCurvePoint(x: 1.0, y: 0.985)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.02),
                    ToneCurvePoint(x: 0.28, y: 0.295),
                    ToneCurvePoint(x: 0.80, y: 0.78),
                    ToneCurvePoint(x: 1.0, y: 0.97)
                ],
                refineSaturation: 12
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: -4, saturation: -8, luminance: 2),
                orange: HSLBandAdjustment(hue: 3, saturation: -6, luminance: 6),
                yellow: HSLBandAdjustment(hue: -14, saturation: -18, luminance: 4),
                green: HSLBandAdjustment(hue: 22, saturation: -18, luminance: -6),
                aqua: HSLBandAdjustment(hue: 8, saturation: -6, luminance: 0),
                blue: HSLBandAdjustment(hue: -8, saturation: -12, luminance: -4)
            )
        ),

        // 3. Classic Street — punchy Classic Chrome street look with brick-rust reds & muted foliage
        VideoFilmLookPreset(
            id: classicStreetID,
            name: "Classic Street",
            category: .film,
            summary: "街拍纪实胶片反差，克制绿叶与沉稳砖红，画面干净利落",
            swatchHexes: ["#1F2D30", "#B86B4B", "#E8DFD1"],
            basic: BasicGradeSettings(
                contrast: 18,
                highlights: -10,
                shadows: -8,
                saturation: -6
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.01),
                    ToneCurvePoint(x: 0.22, y: 0.185),
                    ToneCurvePoint(x: 0.50, y: 0.495),
                    ToneCurvePoint(x: 0.78, y: 0.81),
                    ToneCurvePoint(x: 1.0, y: 0.975)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.25, y: 0.235),
                    ToneCurvePoint(x: 0.75, y: 0.765),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                green: [
                    ToneCurvePoint(x: 0.0, y: 0.008),
                    ToneCurvePoint(x: 0.28, y: 0.275),
                    ToneCurvePoint(x: 0.76, y: 0.75),
                    ToneCurvePoint(x: 1.0, y: 0.99)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.018),
                    ToneCurvePoint(x: 0.25, y: 0.262),
                    ToneCurvePoint(x: 0.76, y: 0.735),
                    ToneCurvePoint(x: 1.0, y: 0.97)
                ],
                refineSaturation: 20
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 8, saturation: -6, luminance: -10),
                orange: HSLBandAdjustment(hue: -3, saturation: -8, luminance: 2),
                yellow: HSLBandAdjustment(hue: -16, saturation: -26, luminance: -4),
                green: HSLBandAdjustment(hue: 18, saturation: -34, luminance: -14),
                aqua: HSLBandAdjustment(hue: -10, saturation: -14, luminance: -6),
                blue: HSLBandAdjustment(hue: -12, saturation: -16, luminance: -8)
            )
        ),

        // 4. Night 800T — tungsten cinema night look (cyan shadows + warm amber neon highlights)
        VideoFilmLookPreset(
            id: night800TID,
            name: "Night 800T",
            category: .cinema,
            summary: "夜景钨丝电影感，冷青暗部与暖橘霓虹高光形成电影层次",
            swatchHexes: ["#0E2233", "#2D8A9E", "#E68A5C"],
            basic: BasicGradeSettings(
                contrast: 12,
                highlights: -16,
                shadows: 6,
                saturation: 6
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.012),
                    ToneCurvePoint(x: 0.22, y: 0.20),
                    ToneCurvePoint(x: 0.50, y: 0.50),
                    ToneCurvePoint(x: 0.78, y: 0.795),
                    ToneCurvePoint(x: 1.0, y: 0.96)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.22, y: 0.195),
                    ToneCurvePoint(x: 0.74, y: 0.765),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.032),
                    ToneCurvePoint(x: 0.26, y: 0.295),
                    ToneCurvePoint(x: 0.76, y: 0.73),
                    ToneCurvePoint(x: 1.0, y: 0.96)
                ],
                refineSaturation: 16
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 6, saturation: 10, luminance: -4),
                orange: HSLBandAdjustment(hue: -4, saturation: 8, luminance: 2),
                yellow: HSLBandAdjustment(hue: -18, saturation: -10, luminance: 0),
                green: HSLBandAdjustment(hue: 26, saturation: -18, luminance: -8),
                aqua: HSLBandAdjustment(hue: -6, saturation: 14, luminance: -4),
                blue: HSLBandAdjustment(hue: -12, saturation: 12, luminance: -8),
                purple: HSLBandAdjustment(hue: -8, saturation: 6, luminance: -4),
                magenta: HSLBandAdjustment(hue: 6, saturation: 8, luminance: -2)
            )
        ),

        // 5. Natural Editorial — clean, refined everyday & commercial look with skin protection
        VideoFilmLookPreset(
            id: naturalEditorialID,
            name: "Natural Editorial",
            category: .editorial,
            summary: "通透自然的商业纪实质感，肤色还原精准，适合日常与旅拍",
            swatchHexes: ["#22252A", "#D4B196", "#F7F4EF"],
            basic: BasicGradeSettings(
                contrast: 8,
                highlights: -10,
                shadows: 6,
                saturation: -4
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.008),
                    ToneCurvePoint(x: 0.25, y: 0.24),
                    ToneCurvePoint(x: 0.50, y: 0.505),
                    ToneCurvePoint(x: 0.76, y: 0.775),
                    ToneCurvePoint(x: 1.0, y: 0.985)
                ],
                refineSaturation: 10
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 2, saturation: -4, luminance: 0),
                orange: HSLBandAdjustment(hue: 0, saturation: -4, luminance: 5),
                yellow: HSLBandAdjustment(hue: -8, saturation: -12, luminance: 2),
                green: HSLBandAdjustment(hue: 10, saturation: -16, luminance: -4),
                aqua: HSLBandAdjustment(hue: -4, saturation: -6, luminance: 0),
                blue: HSLBandAdjustment(hue: -4, saturation: -4, luminance: -4)
            )
        ),

        // 6. Silver Mono — rich silver-halide black & white
        VideoFilmLookPreset(
            id: silverMonoID,
            name: "Silver Mono",
            category: .mono,
            summary: "高质感银盐黑白层次，扎实黑位与细腻中间调过渡",
            swatchHexes: ["#141416", "#7A7D82", "#ECEAE4"],
            basic: BasicGradeSettings(
                contrast: 22,
                highlights: -8,
                shadows: -4,
                saturation: -100
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.01),
                    ToneCurvePoint(x: 0.22, y: 0.175),
                    ToneCurvePoint(x: 0.50, y: 0.50),
                    ToneCurvePoint(x: 0.78, y: 0.825),
                    ToneCurvePoint(x: 1.0, y: 0.98)
                ],
                refineSaturation: 0
            ),
            colorMixer: .default
        ),

        // 7. 日系空气 Pro 400H — airy Japanese portrait look with lifted blue-pastel shadows
        VideoFilmLookPreset(
            id: pro400hID,
            name: "日系空气 Pro 400H",
            category: .portrait,
            summary: "轻盈通透的日系空气感，柔亮肤色与淡淡青蓝阴影",
            swatchHexes: ["#2B3A42", "#A8C7BE", "#F6F2EA"],
            basic: BasicGradeSettings(
                contrast: 4,
                highlights: -18,
                shadows: 8,
                temperature: -3,
                saturation: -4
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.03),
                    ToneCurvePoint(x: 0.25, y: 0.26),
                    ToneCurvePoint(x: 0.50, y: 0.53),
                    ToneCurvePoint(x: 0.78, y: 0.80),
                    ToneCurvePoint(x: 1.0, y: 0.96)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.035),
                    ToneCurvePoint(x: 0.30, y: 0.32),
                    ToneCurvePoint(x: 0.78, y: 0.77),
                    ToneCurvePoint(x: 1.0, y: 0.97)
                ],
                refineSaturation: 10
            ),
            colorMixer: PhotoColorMixerSettings(
                orange: HSLBandAdjustment(hue: 0, saturation: -6, luminance: 6),
                green: HSLBandAdjustment(hue: 8, saturation: -8, luminance: 0),
                blue: HSLBandAdjustment(hue: -6, saturation: 6, luminance: 0)
            )
        ),

        // 8. 富士经典 NC — Fuji Classic Negative punchy contrast & muted greens with film grain
        VideoFilmLookPreset(
            id: classicNegID,
            name: "富士经典 NC",
            category: .film,
            summary: "经典负片高反差与克制低饱和，微青暗部配细腻颗粒",
            swatchHexes: ["#1A2829", "#B57359", "#E9DFCE"],
            basic: BasicGradeSettings(
                contrast: 22,
                highlights: -18,
                shadows: -8,
                temperature: 6,
                saturation: -20
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.025),
                    ToneCurvePoint(x: 0.25, y: 0.21),
                    ToneCurvePoint(x: 0.50, y: 0.50),
                    ToneCurvePoint(x: 0.75, y: 0.79),
                    ToneCurvePoint(x: 1.0, y: 0.955)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.25, y: 0.23),
                    ToneCurvePoint(x: 0.75, y: 0.775),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                green: [
                    ToneCurvePoint(x: 0.0, y: 0.015),
                    ToneCurvePoint(x: 0.28, y: 0.285),
                    ToneCurvePoint(x: 0.76, y: 0.745),
                    ToneCurvePoint(x: 1.0, y: 0.985)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.02),
                    ToneCurvePoint(x: 0.26, y: 0.275),
                    ToneCurvePoint(x: 0.76, y: 0.725),
                    ToneCurvePoint(x: 1.0, y: 0.96)
                ],
                refineSaturation: 35
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 8, saturation: -4, luminance: -8),
                orange: HSLBandAdjustment(hue: -4, saturation: -8, luminance: 4),
                yellow: HSLBandAdjustment(hue: -14, saturation: -20, luminance: -2),
                green: HSLBandAdjustment(hue: 18, saturation: -30, luminance: -12),
                aqua: HSLBandAdjustment(hue: -8, saturation: -12, luminance: -6),
                blue: HSLBandAdjustment(hue: -10, saturation: -14, luminance: -8)
            ),
            effects: VideoEffectsSettings(grain: 14)
        ),

        // 9. 柯达人像 Portra — warm golden skin tones & gentle highlight roll-off
        VideoFilmLookPreset(
            id: portra400ID,
            name: "柯达人像 Portra",
            category: .portrait,
            summary: "温润奶油肤色与自然柔光过渡，人像视频常驻首选",
            swatchHexes: ["#2B2420", "#D9A782", "#F8EFE2"],
            basic: BasicGradeSettings(
                contrast: 6,
                highlights: -20,
                shadows: 6,
                temperature: 5,
                saturation: 2
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.02),
                    ToneCurvePoint(x: 0.26, y: 0.255),
                    ToneCurvePoint(x: 0.52, y: 0.53),
                    ToneCurvePoint(x: 0.80, y: 0.81),
                    ToneCurvePoint(x: 1.0, y: 0.965)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.50, y: 0.515),
                    ToneCurvePoint(x: 0.80, y: 0.815),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.015),
                    ToneCurvePoint(x: 0.50, y: 0.49),
                    ToneCurvePoint(x: 0.82, y: 0.79),
                    ToneCurvePoint(x: 1.0, y: 0.965)
                ],
                refineSaturation: 12
            ),
            colorMixer: PhotoColorMixerSettings(
                orange: HSLBandAdjustment(hue: 0, saturation: -4, luminance: 8),
                yellow: HSLBandAdjustment(hue: -6, saturation: -8, luminance: 2),
                green: HSLBandAdjustment(hue: -12, saturation: -15, luminance: -4)
            ),
            effects: VideoEffectsSettings(grain: 5)
        ),

        // 10. 怀旧琥珀 NN — Nostalgic Negative warm amber highlights & soft shadow depth
        VideoFilmLookPreset(
            id: nostalgicNegID,
            name: "怀旧琥珀 NN",
            category: .film,
            summary: "暖琥珀夕阳光泽与复古柔和暗部，适合旅拍与人文故事",
            swatchHexes: ["#291F18", "#C98752", "#F5DEC0"],
            basic: BasicGradeSettings(
                contrast: 10,
                highlights: -25,
                shadows: 4,
                temperature: 8,
                saturation: -2
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.02),
                    ToneCurvePoint(x: 0.25, y: 0.24),
                    ToneCurvePoint(x: 0.50, y: 0.51),
                    ToneCurvePoint(x: 0.78, y: 0.79),
                    ToneCurvePoint(x: 1.0, y: 0.955)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.35, y: 0.365),
                    ToneCurvePoint(x: 0.75, y: 0.785),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.015),
                    ToneCurvePoint(x: 0.35, y: 0.34),
                    ToneCurvePoint(x: 0.78, y: 0.735),
                    ToneCurvePoint(x: 1.0, y: 0.94)
                ],
                refineSaturation: 16
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 6, saturation: 4, luminance: -4),
                orange: HSLBandAdjustment(hue: -4, saturation: 4, luminance: 4),
                green: HSLBandAdjustment(hue: -10, saturation: -20, luminance: -6),
                blue: HSLBandAdjustment(hue: -8, saturation: -14, luminance: -6)
            ),
            effects: VideoEffectsSettings(grain: 8)
        ),

        // 11. 黑柔朦胧 Mist — dreamy Black Mist highlight halation + fine grain
        VideoFilmLookPreset(
            id: dreamyMistID,
            name: "黑柔朦胧 Mist",
            category: .portrait,
            summary: "自带黑柔滤镜高光晕染与细腻胶片颗粒，营造柔美电影氛围",
            swatchHexes: ["#26242C", "#C5B3BA", "#FAF2EA"],
            basic: BasicGradeSettings(
                contrast: 6,
                highlights: -12,
                shadows: 5,
                temperature: 2,
                saturation: -4
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.025),
                    ToneCurvePoint(x: 0.26, y: 0.265),
                    ToneCurvePoint(x: 0.52, y: 0.53),
                    ToneCurvePoint(x: 0.80, y: 0.805),
                    ToneCurvePoint(x: 1.0, y: 0.96)
                ],
                refineSaturation: 8
            ),
            colorMixer: PhotoColorMixerSettings(
                orange: HSLBandAdjustment(hue: 0, saturation: -4, luminance: 6),
                green: HSLBandAdjustment(hue: 8, saturation: -12, luminance: -2)
            ),
            effects: VideoEffectsSettings(bloom: 38, grain: 12)
        ),

        // 12. 电影青橙 T&O — modern theatrical teal & orange color separation
        VideoFilmLookPreset(
            id: tealOrangeID,
            name: "电影青橙 T&O",
            category: .cinema,
            summary: "院线级青橙冷暖分离，暗部冷青深邃、肤色与灯光温暖立体",
            swatchHexes: ["#0F2B36", "#2A8E9E", "#E89456"],
            basic: BasicGradeSettings(
                contrast: 14,
                highlights: -12,
                shadows: -4,
                saturation: 8
            ),
            toneCurve: ToneCurveSettings(
                rgb: [
                    ToneCurvePoint(x: 0.0, y: 0.01),
                    ToneCurvePoint(x: 0.24, y: 0.215),
                    ToneCurvePoint(x: 0.50, y: 0.505),
                    ToneCurvePoint(x: 0.78, y: 0.805),
                    ToneCurvePoint(x: 1.0, y: 0.97)
                ],
                red: [
                    ToneCurvePoint(x: 0.0, y: 0.0),
                    ToneCurvePoint(x: 0.24, y: 0.21),
                    ToneCurvePoint(x: 0.74, y: 0.775),
                    ToneCurvePoint(x: 1.0, y: 1.0)
                ],
                blue: [
                    ToneCurvePoint(x: 0.0, y: 0.03),
                    ToneCurvePoint(x: 0.26, y: 0.295),
                    ToneCurvePoint(x: 0.76, y: 0.715),
                    ToneCurvePoint(x: 1.0, y: 0.955)
                ],
                refineSaturation: 18
            ),
            colorMixer: PhotoColorMixerSettings(
                red: HSLBandAdjustment(hue: 6, saturation: 8, luminance: -4),
                orange: HSLBandAdjustment(hue: -4, saturation: 10, luminance: 4),
                yellow: HSLBandAdjustment(hue: -18, saturation: -14, luminance: 0),
                green: HSLBandAdjustment(hue: 28, saturation: -20, luminance: -8),
                aqua: HSLBandAdjustment(hue: -6, saturation: 16, luminance: -4),
                blue: HSLBandAdjustment(hue: -16, saturation: 14, luminance: -8)
            )
        )
    ]

    public static func preset(id: UUID, userPresets: [VideoFilmLookPreset] = []) -> VideoFilmLookPreset? {
        if let builtIn = builtInPresets.first(where: { $0.id == id }) {
            return builtIn
        }
        return userPresets.first(where: { $0.id == id })
    }
}

// MARK: - Local Custom Video Preset Persistence

public enum VideoPresetStore {
    private static var storeURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("VeyoVideoPresets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("user_video_presets.json")
    }

    public static func loadUserPresets() -> [VideoFilmLookPreset] {
        let url = storeURL
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return (try? decoder.decode([VideoFilmLookPreset].self, from: data)) ?? []
    }

    public static func saveUserPresets(_ presets: [VideoFilmLookPreset]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(presets) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}

// MARK: - Smart Auto-Grade Analysis & Proposal Models

public enum VideoSmartKeyTone: String, Codable, Hashable, Sendable {
    case lowKey
    case normal
    case highKey

    public var displayName: String {
        switch self {
        case .lowKey: return "暗调 / 夜景"
        case .normal: return "均衡光比"
        case .highKey: return "明亮高调"
        }
    }
}

public enum VideoSmartSceneTag: String, Codable, Hashable, Sendable {
    case portrait
    case nightNeon
    case natureOutdoor
    case urbanStreet
    case general

    public var displayName: String {
        switch self {
        case .portrait: return "人像场景"
        case .nightNeon: return "夜景 / 暗光"
        case .natureOutdoor: return "自然风光"
        case .urbanStreet: return "城市街拍"
        case .general: return "日常纪实"
        }
    }

    public var symbolName: String {
        switch self {
        case .portrait: return "person.crop.circle"
        case .nightNeon: return "moon.stars"
        case .natureOutdoor: return "leaf"
        case .urbanStreet: return "building.2"
        case .general: return "film"
        }
    }
}

/// Aggregated Rec.709 color & luma telemetry extracted from a single sampled keyframe.
public struct VideoFrameColorMetrics: Codable, Equatable, Hashable, Sendable {
    public let timestampSeconds: Double
    public let lumaP02: Double
    public let lumaP05: Double
    public let lumaP50: Double
    public let lumaP95: Double
    public let lumaP98: Double
    public let highlightClipRatio: Double
    public let shadowCrushRatio: Double
    public let meanShadowRGB: [Double]
    public let meanMidtoneRGB: [Double]
    public let meanSaturation: Double
    public let vividGreenRatio: Double
    public let skinPixelRatio: Double
    public let faceCount: Int
    public let sceneLabels: [String]

    public init(
        timestampSeconds: Double,
        lumaP02: Double,
        lumaP05: Double,
        lumaP50: Double,
        lumaP95: Double,
        lumaP98: Double,
        highlightClipRatio: Double,
        shadowCrushRatio: Double,
        meanShadowRGB: [Double],
        meanMidtoneRGB: [Double],
        meanSaturation: Double,
        vividGreenRatio: Double,
        skinPixelRatio: Double,
        faceCount: Int = 0,
        sceneLabels: [String] = []
    ) {
        self.timestampSeconds = timestampSeconds
        self.lumaP02 = lumaP02
        self.lumaP05 = lumaP05
        self.lumaP50 = lumaP50
        self.lumaP95 = lumaP95
        self.lumaP98 = lumaP98
        self.highlightClipRatio = highlightClipRatio
        self.shadowCrushRatio = shadowCrushRatio
        self.meanShadowRGB = meanShadowRGB
        self.meanMidtoneRGB = meanMidtoneRGB
        self.meanSaturation = meanSaturation
        self.vividGreenRatio = vividGreenRatio
        self.skinPixelRatio = skinPixelRatio
        self.faceCount = faceCount
        self.sceneLabels = sceneLabels
    }
}

/// One concrete, previewable smart-grade proposal (Balance + Scene-matched Film Look).
public struct VideoSmartGradeProposal: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let presetID: UUID
    public let title: String
    public let subtitle: String
    public let swatchHexes: [String]
    public let defaultIntensity: Double
    public let grade: MobileGradeConfiguration

    public init(
        id: String,
        presetID: UUID,
        title: String,
        subtitle: String,
        swatchHexes: [String],
        defaultIntensity: Double,
        grade: MobileGradeConfiguration
    ) {
        self.id = id
        self.presetID = presetID
        self.title = title
        self.subtitle = subtitle
        self.swatchHexes = swatchHexes
        self.defaultIntensity = defaultIntensity
        self.grade = grade
    }
}

/// Complete on-device smart-grade analysis result for a video clip.
public struct VideoSmartGradeAnalysis: Equatable, Sendable {
    public let clipID: UUID
    public let keyTone: VideoSmartKeyTone
    public let sceneTag: VideoSmartSceneTag
    public let diagnosisTags: [String]
    public let lightingVarianceWarning: String?
    public let balanceGrade: MobileGradeConfiguration
    public let proposals: [VideoSmartGradeProposal]
    public let frameMetrics: [VideoFrameColorMetrics]

    public init(
        clipID: UUID,
        keyTone: VideoSmartKeyTone,
        sceneTag: VideoSmartSceneTag,
        diagnosisTags: [String],
        lightingVarianceWarning: String?,
        balanceGrade: MobileGradeConfiguration,
        proposals: [VideoSmartGradeProposal],
        frameMetrics: [VideoFrameColorMetrics]
    ) {
        self.clipID = clipID
        self.keyTone = keyTone
        self.sceneTag = sceneTag
        self.diagnosisTags = diagnosisTags
        self.lightingVarianceWarning = lightingVarianceWarning
        self.balanceGrade = balanceGrade
        self.proposals = proposals
        self.frameMetrics = frameMetrics
    }
}

// MARK: - Deterministic 3-Stage Predictor (macOS Parity)

public enum VideoSmartGradePredictor {
    public static func predict(
        clipID: UUID,
        baseGrade: MobileGradeConfiguration,
        frameMetrics: [VideoFrameColorMetrics]
    ) -> VideoSmartGradeAnalysis {
        guard !frameMetrics.isEmpty else {
            return fallbackAnalysis(clipID: clipID, baseGrade: baseGrade)
        }

        // Aggregate across sampled keyframes using median for robustness
        let p02 = median(frameMetrics.map(\.lumaP02))
        let p05 = median(frameMetrics.map(\.lumaP05))
        let p50 = median(frameMetrics.map(\.lumaP50))
        let p95 = median(frameMetrics.map(\.lumaP95))
        let p98 = median(frameMetrics.map(\.lumaP98))
        let highlightClip = median(frameMetrics.map(\.highlightClipRatio))
        let shadowCrush = median(frameMetrics.map(\.shadowCrushRatio))
        let meanSat = median(frameMetrics.map(\.meanSaturation))
        let vividGreen = median(frameMetrics.map(\.vividGreenRatio))
        let skinRatio = median(frameMetrics.map(\.skinPixelRatio))
        let maxFaces = frameMetrics.map(\.faceCount).max() ?? 0
        let allLabels = Set(frameMetrics.flatMap { $0.sceneLabels.map { $0.lowercased() } })

        // Lighting variance check across clip duration
        let p50Values = frameMetrics.map(\.lumaP50)
        let lumaSpread = (p50Values.max() ?? p50) - (p50Values.min() ?? p50)
        let lightingWarning: String? = lumaSpread > 0.22
            ? "片段内光线变化较大，建议在工作区切分后再分别预测"
            : nil

        // Stage 1: Classify key tone & semantic scene
        let keyTone: VideoSmartKeyTone
        if p50 < 0.24 && p95 < 0.72 {
            keyTone = .lowKey
        } else if p50 > 0.60 && p05 > 0.16 {
            keyTone = .highKey
        } else {
            keyTone = .normal
        }

        let sceneTag = classifyScene(
            keyTone: keyTone,
            faceCount: maxFaces,
            skinRatio: skinRatio,
            vividGreen: vividGreen,
            labels: allLabels
        )

        // Stage 2: Technical Balance (Exposure, Contrast, Highlights/Shadows, White Balance)
        var tags: [String] = []
        tags.append(sceneTag.displayName)
        if baseGrade.inputProfile.isLog {
            tags.append(baseGrade.inputProfile.pillLabel)
        }

        let targetMidtone: Double
        switch keyTone {
        case .lowKey: targetMidtone = 0.28
        case .normal: targetMidtone = 0.44
        case .highKey: targetMidtone = 0.56
        }

        // Conservative exposure solve (clamped to [-0.85, +0.95] EV)
        let safeP50 = max(p50, 0.04)
        var exposureDelta = log2(targetMidtone / safeP50) * 0.62
        if highlightClip > 0.04 && exposureDelta > 0 {
            exposureDelta *= 0.35
        }
        exposureDelta = clamp(exposureDelta, min: -0.85, max: 0.95)
        if abs(exposureDelta) < 0.06 { exposureDelta = 0 }

        if p50 < 0.30 && keyTone != .lowKey {
            tags.append("欠曝补偿")
        } else if highlightClip > 0.035 || p98 > 0.94 {
            tags.append("高光保护")
        }

        // Highlights / Shadows recovery
        var highlightsDelta: Double = 0
        if highlightClip > 0.025 || p98 > 0.92 {
            highlightsDelta = clamp(-(highlightClip * 220.0 + max(0, p98 - 0.88) * 140.0), min: -34, max: -6)
        }
        var shadowsDelta: Double = 0
        if shadowCrush > 0.08 || p05 < 0.06 {
            shadowsDelta = clamp(shadowCrush * 95.0 + max(0, 0.08 - p05) * 160.0, min: 4, max: 26)
            if keyTone == .lowKey {
                shadowsDelta *= 0.55
            }
            tags.append("暗部细节提亮")
        }

        // Contrast solve based on dynamic spread
        let spread = max(0.05, p95 - p05)
        var contrastDelta: Double = 0
        if spread < 0.50 {
            contrastDelta = clamp((0.56 - spread) * 58.0, min: 4, max: 20)
            tags.append("反差偏平")
        } else if spread > 0.82 {
            contrastDelta = clamp(-(spread - 0.78) * 45.0, min: -14, max: -3)
        }

        // White balance solve from midtone + shadow RGB bias (damped for intentional mood)
        let avgMidR = median(frameMetrics.compactMap { $0.meanMidtoneRGB.count == 3 ? $0.meanMidtoneRGB[0] : nil })
        let avgMidG = median(frameMetrics.compactMap { $0.meanMidtoneRGB.count == 3 ? $0.meanMidtoneRGB[1] : nil })
        let avgMidB = median(frameMetrics.compactMap { $0.meanMidtoneRGB.count == 3 ? $0.meanMidtoneRGB[2] : nil })

        let rbImbalance = (avgMidB - avgMidR) / max(0.08, (avgMidR + avgMidG + avgMidB) / 3.0)
        let greenCast = (avgMidG - 0.5 * (avgMidR + avgMidB)) / max(0.08, (avgMidR + avgMidG + avgMidB) / 3.0)

        let wbDamping = (sceneTag == .nightNeon || keyTone == .lowKey) ? 0.35 : 0.60
        var tempDelta = clamp(rbImbalance * 75.0 * wbDamping, min: -22, max: 22)
        var tintDelta = clamp(greenCast * 65.0 * wbDamping, min: -14, max: 14)

        if abs(tempDelta) < 2.5 { tempDelta = 0 }
        if abs(tintDelta) < 2.0 { tintDelta = 0 }

        if tempDelta > 5 {
            tags.append("白平衡偏冷")
        } else if tempDelta < -5 {
            tags.append("白平衡偏暖")
        }

        // Mild saturation floor for flat footage
        var satDelta: Double = 0
        if meanSat < 0.14 {
            satDelta = clamp((0.18 - meanSat) * 90.0, min: 3, max: 12)
        } else if meanSat > 0.42 {
            satDelta = clamp(-(meanSat - 0.40) * 45.0, min: -10, max: -2)
        }

        // Build technical balance grade preserving inputProfile, toneMapping, trimRange, pointColor
        var balanceGrade = baseGrade
        balanceGrade.lookPresetID = nil
        balanceGrade.toneCurve = .default
        balanceGrade.colorMixer = .default
        balanceGrade.basic = BasicGradeSettings(
            exposure: roundTo(exposureDelta, places: 2),
            contrast: roundTo(contrastDelta, places: 1),
            highlights: roundTo(highlightsDelta, places: 1),
            shadows: roundTo(shadowsDelta, places: 1),
            whites: 0,
            blacks: p02 > 0.08 ? -4 : 0,
            temperature: roundTo(tempDelta, places: 1),
            tint: roundTo(tintDelta, places: 1),
            texture: 0,
            clarity: 0,
            dehaze: 0,
            vibrance: 0,
            saturation: roundTo(satDelta, places: 1)
        )

        // Stage 3: Select 3 scene-matched Film Look proposals
        let proposalSpecs = recommendedSpecs(for: sceneTag)
        let proposals: [VideoSmartGradeProposal] = proposalSpecs.compactMap { spec in
            guard let preset = VideoFilmLookPreset.preset(id: spec.presetID) else { return nil }
            let composed = compose(balance: balanceGrade, with: preset, intensity: spec.defaultIntensity)
            return VideoSmartGradeProposal(
                id: "proposal-\(preset.id.uuidString)",
                presetID: preset.id,
                title: preset.name,
                subtitle: spec.reason,
                swatchHexes: preset.swatchHexes,
                defaultIntensity: spec.defaultIntensity,
                grade: composed
            )
        }

        let uniqueTags = Array(NSOrderedSet(array: tags).compactMap { $0 as? String }.prefix(4))
        return VideoSmartGradeAnalysis(
            clipID: clipID,
            keyTone: keyTone,
            sceneTag: sceneTag,
            diagnosisTags: uniqueTags,
            lightingVarianceWarning: lightingWarning,
            balanceGrade: balanceGrade,
            proposals: proposals,
            frameMetrics: frameMetrics
        )
    }

    /// Re-blends a proposal's Film Look at a custom intensity on top of the balance grade.
    public static func blendProposal(
        balanceGrade: MobileGradeConfiguration,
        preset: VideoFilmLookPreset,
        intensity: Double,
        preserveBalance: Bool
    ) -> MobileGradeConfiguration {
        if preserveBalance {
            return compose(balance: balanceGrade, with: preset, intensity: intensity)
        } else {
            return preset.apply(to: balanceGrade, intensity: intensity, preserveBalance: false)
        }
    }

    /// Combines technical balance with a modern film look (additive basic deltas, scaled curves & HSL).
    public static func compose(
        balance: MobileGradeConfiguration,
        with preset: VideoFilmLookPreset,
        intensity: Double
    ) -> MobileGradeConfiguration {
        let t = clamp(intensity, min: 0.0, max: 1.0)
        var styled = preset.apply(to: balance, intensity: t, preserveBalance: true)

        styled.basic.exposure = balance.basic.exposure
        styled.basic.temperature = balance.basic.temperature
        styled.basic.tint = balance.basic.tint
        styled.basic.contrast = clamp(balance.basic.contrast + preset.basic.contrast * t, min: -100, max: 100)
        styled.basic.highlights = clamp(balance.basic.highlights + preset.basic.highlights * t, min: -100, max: 100)
        styled.basic.shadows = clamp(balance.basic.shadows + preset.basic.shadows * t, min: -100, max: 100)
        styled.basic.whites = clamp(balance.basic.whites + preset.basic.whites * t, min: -100, max: 100)
        styled.basic.blacks = clamp(balance.basic.blacks + preset.basic.blacks * t, min: -100, max: 100)
        styled.basic.saturation = clamp(balance.basic.saturation + preset.basic.saturation * t, min: -100, max: 100)
        return styled
    }

    private struct ProposalSpec {
        let presetID: UUID
        let defaultIntensity: Double
        let reason: String
    }

    private static func recommendedSpecs(for scene: VideoSmartSceneTag) -> [ProposalSpec] {
        switch scene {
        case .portrait:
            return [
                ProposalSpec(presetID: VideoFilmLookPreset.fujiEternaID, defaultIntensity: 0.80, reason: "柔和肤色与高光过渡，人像首选"),
                ProposalSpec(presetID: VideoFilmLookPreset.naturalEditorialID, defaultIntensity: 0.85, reason: "真实肤色还原，干净商业通透感"),
                ProposalSpec(presetID: VideoFilmLookPreset.kodak2383ID, defaultIntensity: 0.72, reason: "电影感暖调高光与胶片反差")
            ]
        case .nightNeon:
            return [
                ProposalSpec(presetID: VideoFilmLookPreset.night800TID, defaultIntensity: 0.85, reason: "压稳暗部噪点，突出夜景冷暖氛围"),
                ProposalSpec(presetID: VideoFilmLookPreset.kodak2383ID, defaultIntensity: 0.75, reason: "深邃电影印片暗部与温润灯光"),
                ProposalSpec(presetID: VideoFilmLookPreset.classicStreetID, defaultIntensity: 0.72, reason: "利落街拍反差与克制霓虹色")
            ]
        case .natureOutdoor:
            return [
                ProposalSpec(presetID: VideoFilmLookPreset.fujiEternaID, defaultIntensity: 0.82, reason: "高级青绿植被色调与宽广动态感"),
                ProposalSpec(presetID: VideoFilmLookPreset.kodak2383ID, defaultIntensity: 0.80, reason: "经典胶片暖阳高光与深蓝天空"),
                ProposalSpec(presetID: VideoFilmLookPreset.naturalEditorialID, defaultIntensity: 0.80, reason: "自然通透还原，适合风景记录")
            ]
        case .urbanStreet:
            return [
                ProposalSpec(presetID: VideoFilmLookPreset.classicStreetID, defaultIntensity: 0.84, reason: "建筑线条与街拍砖红质感强化"),
                ProposalSpec(presetID: VideoFilmLookPreset.kodak2383ID, defaultIntensity: 0.78, reason: "经典电影质感与厚重色彩密度"),
                ProposalSpec(presetID: VideoFilmLookPreset.silverMonoID, defaultIntensity: 0.85, reason: "银盐黑白光影，突出几何层次")
            ]
        case .general:
            return [
                ProposalSpec(presetID: VideoFilmLookPreset.kodak2383ID, defaultIntensity: 0.78, reason: "通用电影胶片质感，色彩饱满耐看"),
                ProposalSpec(presetID: VideoFilmLookPreset.naturalEditorialID, defaultIntensity: 0.85, reason: "干净通透的日常与旅拍纪实风格"),
                ProposalSpec(presetID: VideoFilmLookPreset.fujiEternaID, defaultIntensity: 0.80, reason: "柔和低反差胶片，高光温润顺滑")
            ]
        }
    }

    private static func classifyScene(
        keyTone: VideoSmartKeyTone,
        faceCount: Int,
        skinRatio: Double,
        vividGreen: Double,
        labels: Set<String>
    ) -> VideoSmartSceneTag {
        if faceCount > 0 || skinRatio > 0.14 || labels.contains(where: { $0.contains("portrait") || $0.contains("person") || $0.contains("people") }) {
            return .portrait
        }
        if keyTone == .lowKey || labels.contains(where: { $0.contains("night") || $0.contains("neon") || $0.contains("concert") || $0.contains("stage") }) {
            return .nightNeon
        }
        if vividGreen > 0.16 || labels.contains(where: { $0.contains("forest") || $0.contains("tree") || $0.contains("plant") || $0.contains("mountain") || $0.contains("sky") || $0.contains("beach") || $0.contains("nature") || $0.contains("landscape") }) {
            return .natureOutdoor
        }
        if labels.contains(where: { $0.contains("street") || $0.contains("city") || $0.contains("building") || $0.contains("architecture") || $0.contains("urban") || $0.contains("car") }) {
            return .urbanStreet
        }
        return .general
    }

    private static func fallbackAnalysis(
        clipID: UUID,
        baseGrade: MobileGradeConfiguration
    ) -> VideoSmartGradeAnalysis {
        let specs = recommendedSpecs(for: .general)
        let proposals: [VideoSmartGradeProposal] = specs.compactMap { spec in
            guard let preset = VideoFilmLookPreset.preset(id: spec.presetID) else { return nil }
            return VideoSmartGradeProposal(
                id: "proposal-\(preset.id.uuidString)",
                presetID: preset.id,
                title: preset.name,
                subtitle: spec.reason,
                swatchHexes: preset.swatchHexes,
                defaultIntensity: spec.defaultIntensity,
                grade: preset.apply(to: baseGrade, intensity: spec.defaultIntensity, preserveBalance: true)
            )
        }
        return VideoSmartGradeAnalysis(
            clipID: clipID,
            keyTone: .normal,
            sceneTag: .general,
            diagnosisTags: ["日常纪实"],
            lightingVarianceWarning: nil,
            balanceGrade: baseGrade,
            proposals: proposals,
            frameMetrics: []
        )
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    private static func clamp(_ v: Double, min low: Double, max high: Double) -> Double {
        Swift.min(Swift.max(v, low), high)
    }

    private static func roundTo(_ v: Double, places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (v * factor).rounded() / factor
    }
}
