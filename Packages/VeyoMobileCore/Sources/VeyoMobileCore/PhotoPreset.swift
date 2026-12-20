import Foundation

/// Color and atmosphere recipe shared by built-in film presets, smart auto-enhance, and user presets.
/// Applying a recipe intentionally leaves crop, rotation, and local masks intact.
public struct PhotoPresetRecipe: Codable, Equatable, Hashable, Sendable {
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
    public var bloom: Double
    public var grain: Double
    public var isMonochrome: Bool

    public static let identity = PhotoPresetRecipe()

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
        pointColor: PhotoPointColorSettings = .default,
        bloom: Double = 0,
        grain: Double = 0,
        isMonochrome: Bool = false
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
        self.bloom = min(max(bloom, 0.0), 100.0)
        self.grain = min(max(grain, 0.0), 100.0)
        self.isMonochrome = isMonochrome
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, whites, blacks
        case temperature, tint, texture, clarity, dehaze, vibrance, saturation
        case toneCurve, colorMixer, pointColor, bloom, grain, isMonochrome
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
        self.bloom = min(max(try container.decodeIfPresent(Double.self, forKey: .bloom) ?? 0, 0.0), 100.0)
        self.grain = min(max(try container.decodeIfPresent(Double.self, forKey: .grain) ?? 0, 0.0), 100.0)
        self.isMonochrome = try container.decodeIfPresent(Bool.self, forKey: .isMonochrome) ?? false
    }

    public static func from(_ grade: PhotoGradeSettings) -> PhotoPresetRecipe {
        PhotoPresetRecipe(
            exposure: grade.exposure,
            contrast: grade.contrast,
            highlights: grade.highlights,
            shadows: grade.shadows,
            whites: grade.whites,
            blacks: grade.blacks,
            temperature: grade.temperature,
            tint: grade.tint,
            texture: grade.texture,
            clarity: grade.clarity,
            dehaze: grade.dehaze,
            vibrance: grade.vibrance,
            saturation: grade.saturation,
            toneCurve: grade.toneCurve,
            colorMixer: grade.colorMixer,
            pointColor: grade.pointColor,
            bloom: grade.bloom,
            grain: grade.grain,
            isMonochrome: grade.isMonochrome
        )
    }

    /// Interpolates the recipe linearly between neutral (`0.0`) and full strength (`1.0`).
    public func scaled(by intensity: Double) -> PhotoPresetRecipe {
        let t = min(max(intensity, 0.0), 1.0)
        if t >= 0.9999 {
            return self
        }
        if t <= 0.0001 {
            return .identity
        }

        func scaleCurve(_ pts: [ToneCurvePoint]) -> [ToneCurvePoint] {
            pts.map { pt in
                ToneCurvePoint(
                    id: pt.id,
                    x: pt.x,
                    y: pt.x + (pt.y - pt.x) * t
                )
            }
        }

        let scaledCurve = ToneCurveSettings(
            rgb: scaleCurve(toneCurve.rgb),
            red: scaleCurve(toneCurve.red),
            green: scaleCurve(toneCurve.green),
            blue: scaleCurve(toneCurve.blue),
            refineSaturation: toneCurve.refineSaturation * t,
            isEnabled: toneCurve.isEnabled
        )

        var scaledMixer = PhotoColorMixerSettings(isEnabled: colorMixer.isEnabled)
        for band in HSLColorBand.allCases {
            let b = colorMixer[band]
            scaledMixer[band] = HSLBandAdjustment(
                hue: b.hue * t,
                saturation: b.saturation * t,
                luminance: b.luminance * t
            )
        }

        let scaledPointColor = PhotoPointColorSettings(
            swatches: pointColor.swatches.map { swatch in
                PhotoPointColorSwatch(
                    id: swatch.id,
                    sampledColorHSL: swatch.sampledColorHSL,
                    hueShift: swatch.hueShift * t,
                    saturationShift: swatch.saturationShift * t,
                    luminanceShift: swatch.luminanceShift * t,
                    range: swatch.range
                )
            },
            isEnabled: pointColor.isEnabled
        )

        return PhotoPresetRecipe(
            exposure: exposure * t,
            contrast: contrast * t,
            highlights: highlights * t,
            shadows: shadows * t,
            whites: whites * t,
            blacks: blacks * t,
            temperature: temperature * t,
            tint: tint * t,
            texture: texture * t,
            clarity: clarity * t,
            dehaze: dehaze * t,
            vibrance: vibrance * t,
            saturation: saturation * t,
            toneCurve: scaledCurve,
            colorMixer: scaledMixer,
            pointColor: scaledPointColor,
            bloom: bloom * t,
            grain: grain * t,
            isMonochrome: isMonochrome && t > 0.001
        )
    }
}

extension PhotoGradeSettings {
    /// Non-destructively applies a color/atmosphere preset while preserving existing crop, rotation, and AI/brush masks.
    public mutating func applyPresetRecipe(_ recipe: PhotoPresetRecipe, presetID: String?, intensity: Double) {
        let clampedIntensity = min(max(intensity, 0.0), 1.0)
        let scaled = recipe.scaled(by: clampedIntensity)
        exposure = scaled.exposure
        contrast = scaled.contrast
        highlights = scaled.highlights
        shadows = scaled.shadows
        whites = scaled.whites
        blacks = scaled.blacks
        temperature = scaled.temperature
        tint = scaled.tint
        texture = scaled.texture
        clarity = scaled.clarity
        dehaze = scaled.dehaze
        vibrance = scaled.vibrance
        saturation = scaled.saturation
        toneCurve = scaled.toneCurve
        colorMixer = scaled.colorMixer
        pointColor = scaled.pointColor
        bloom = scaled.bloom
        grain = scaled.grain
        isMonochrome = scaled.isMonochrome
        activePresetID = presetID
        presetIntensity = clampedIntensity
    }
}

/// Built-in or user-saved photo preset.
public struct PhotoPreset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var subtitle: String
    public let isBuiltIn: Bool
    public var recipe: PhotoPresetRecipe
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public static let originalID = "builtin.original"
    public static let autoEnhanceID = "builtin.auto_enhance"

    public init(
        id: String = "user.\(UUID().uuidString)",
        name: String,
        subtitle: String = "",
        isBuiltIn: Bool = false,
        recipe: PhotoPresetRecipe,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.isBuiltIn = isBuiltIn
        self.recipe = recipe
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.isDeleted = isDeleted
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, subtitle, isBuiltIn, recipe, createdAt, updatedAt, isDeleted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? "user.\(UUID().uuidString)"
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "自定义预设"
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.recipe = try container.decodeIfPresent(PhotoPresetRecipe.self, forKey: .recipe) ?? .identity
        let decodedCreatedAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.createdAt = decodedCreatedAt
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? decodedCreatedAt
        self.isDeleted = try container.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    }

    // MARK: - 6 Built-in Film / Vintage / Dreamy / B&W Presets

    public static let builtInPresets: [PhotoPreset] = [
        // 1. 日系空气 (Pro 400H 清新绿调)
        PhotoPreset(
            id: "builtin.pro400h",
            name: "日系空气",
            subtitle: "Pro 400H",
            isBuiltIn: true,
            recipe: PhotoPresetRecipe(
                exposure: 0.0,
                contrast: 4,
                highlights: -18,
                shadows: 8,
                temperature: -3,
                saturation: -4,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.25, y: 0.255),
                        ToneCurvePoint(x: 0.52, y: 0.545),
                        ToneCurvePoint(x: 0.82, y: 0.825),
                        ToneCurvePoint(x: 1.0, y: 0.98)
                    ],
                    blue: [
                        ToneCurvePoint(x: 0.0, y: 0.02),
                        ToneCurvePoint(x: 0.30, y: 0.312),
                        ToneCurvePoint(x: 0.70, y: 0.70),
                        ToneCurvePoint(x: 1.0, y: 0.995)
                    ],
                    refineSaturation: 10
                ),
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: 0, saturation: -6, luminance: 6),
                    green: HSLBandAdjustment(hue: 8, saturation: -8, luminance: 0),
                    blue: HSLBandAdjustment(hue: -6, saturation: 6, luminance: 0)
                ),
                bloom: 0,
                grain: 0
            )
        ),

        // 2. 富士经典 (Classic Neg / NC)
        PhotoPreset(
            id: "builtin.classic_neg",
            name: "富士经典",
            subtitle: "NC",
            isBuiltIn: true,
            recipe: PhotoPresetRecipe(
                exposure: 0.0,
                contrast: 22,
                highlights: -18,
                shadows: -8,
                temperature: 6,
                saturation: -20,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.02),
                        ToneCurvePoint(x: 0.22, y: 0.18),
                        ToneCurvePoint(x: 0.50, y: 0.50),
                        ToneCurvePoint(x: 0.78, y: 0.83),
                        ToneCurvePoint(x: 1.0, y: 0.96)
                    ],
                    red: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.25, y: 0.225),
                        ToneCurvePoint(x: 0.75, y: 0.775),
                        ToneCurvePoint(x: 1.0, y: 1.0)
                    ],
                    green: [
                        ToneCurvePoint(x: 0.0, y: 0.015),
                        ToneCurvePoint(x: 0.30, y: 0.315),
                        ToneCurvePoint(x: 0.75, y: 0.76),
                        ToneCurvePoint(x: 1.0, y: 0.99)
                    ],
                    blue: [
                        ToneCurvePoint(x: 0.0, y: 0.025),
                        ToneCurvePoint(x: 0.25, y: 0.27),
                        ToneCurvePoint(x: 0.78, y: 0.745),
                        ToneCurvePoint(x: 1.0, y: 0.94)
                    ],
                    refineSaturation: 35
                ),
                colorMixer: PhotoColorMixerSettings(
                    red: HSLBandAdjustment(hue: 8, saturation: 12, luminance: -8),
                    orange: HSLBandAdjustment(hue: -6, saturation: -10, luminance: 10),
                    yellow: HSLBandAdjustment(hue: -14, saturation: -26, luminance: -4),
                    green: HSLBandAdjustment(hue: 32, saturation: -34, luminance: -18),
                    aqua: HSLBandAdjustment(hue: 12, saturation: -22, luminance: -12),
                    blue: HSLBandAdjustment(hue: -10, saturation: -18, luminance: -14)
                ),
                grain: 14
            )
        ),

        // 3. 柯达人像 (Portra 400)
        PhotoPreset(
            id: "builtin.portra400",
            name: "柯达人像",
            subtitle: "Portra",
            isBuiltIn: true,
            recipe: PhotoPresetRecipe(
                exposure: 0.0,
                contrast: 6,
                highlights: -20,
                shadows: 6,
                temperature: 5,
                saturation: 2,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.01),
                        ToneCurvePoint(x: 0.24, y: 0.225),
                        ToneCurvePoint(x: 0.50, y: 0.505),
                        ToneCurvePoint(x: 0.76, y: 0.78),
                        ToneCurvePoint(x: 1.0, y: 0.985)
                    ],
                    red: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.45, y: 0.45),
                        ToneCurvePoint(x: 0.80, y: 0.815),
                        ToneCurvePoint(x: 1.0, y: 1.0)
                    ],
                    blue: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.45, y: 0.45),
                        ToneCurvePoint(x: 0.80, y: 0.785),
                        ToneCurvePoint(x: 1.0, y: 0.985)
                    ],
                    refineSaturation: 15
                ),
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: 0, saturation: -4, luminance: 8),
                    yellow: HSLBandAdjustment(hue: 0, saturation: -8, luminance: 0),
                    green: HSLBandAdjustment(hue: -12, saturation: -15, luminance: 0)
                ),
                bloom: 0,
                grain: 5
            )
        ),

        // 4. 怀旧琥珀 (Nostalgic Neg / NN)
        PhotoPreset(
            id: "builtin.nostalgic_neg",
            name: "怀旧琥珀",
            subtitle: "NN",
            isBuiltIn: true,
            recipe: PhotoPresetRecipe(
                exposure: 0.0,
                contrast: 10,
                highlights: -25,
                shadows: 4,
                temperature: 8,
                saturation: -2,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.015),
                        ToneCurvePoint(x: 0.22, y: 0.20),
                        ToneCurvePoint(x: 0.50, y: 0.50),
                        ToneCurvePoint(x: 0.78, y: 0.805),
                        ToneCurvePoint(x: 1.0, y: 0.975)
                    ],
                    red: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.50, y: 0.52),
                        ToneCurvePoint(x: 1.0, y: 1.0)
                    ],
                    blue: [
                        ToneCurvePoint(x: 0.0, y: 0.01),
                        ToneCurvePoint(x: 0.25, y: 0.26),
                        ToneCurvePoint(x: 0.78, y: 0.75),
                        ToneCurvePoint(x: 1.0, y: 0.97)
                    ],
                    refineSaturation: 20
                ),
                colorMixer: PhotoColorMixerSettings(
                    red: HSLBandAdjustment(hue: 0, saturation: 8, luminance: -6),
                    orange: HSLBandAdjustment(hue: -6, saturation: 6, luminance: 0),
                    green: HSLBandAdjustment(hue: 0, saturation: -12, luminance: 0),
                    blue: HSLBandAdjustment(hue: -8, saturation: 0, luminance: -10)
                ),
                bloom: 0,
                grain: 8
            )
        ),

        // 5. 黑柔朦胧 (Dreamy Mist)
        PhotoPreset(
            id: "builtin.dreamy_mist",
            name: "黑柔朦胧",
            subtitle: "黑柔",
            isBuiltIn: true,
            recipe: PhotoPresetRecipe(
                exposure: 0.0,
                contrast: 6,
                highlights: -12,
                shadows: 5,
                temperature: 2,
                saturation: -4,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.015),
                        ToneCurvePoint(x: 0.24, y: 0.23),
                        ToneCurvePoint(x: 0.50, y: 0.505),
                        ToneCurvePoint(x: 0.78, y: 0.795),
                        ToneCurvePoint(x: 1.0, y: 0.965)
                    ],
                    refineSaturation: 10
                ),
                colorMixer: .default,
                bloom: 38,
                grain: 12
            )
        ),

        // 6. 胶片黑白 (Classic B&W)
        PhotoPreset(
            id: "builtin.classic_bw",
            name: "胶片黑白",
            subtitle: "B&W",
            isBuiltIn: true,
            recipe: PhotoPresetRecipe(
                exposure: 0.0,
                contrast: 14,
                highlights: -15,
                shadows: 4,
                temperature: 0,
                saturation: 0,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.22, y: 0.185),
                        ToneCurvePoint(x: 0.50, y: 0.505),
                        ToneCurvePoint(x: 0.78, y: 0.82),
                        ToneCurvePoint(x: 1.0, y: 0.99)
                    ]
                ),
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: 0, saturation: 0, luminance: 10),
                    blue: HSLBandAdjustment(hue: 0, saturation: 0, luminance: -18)
                ),
                bloom: 0,
                grain: 14,
                isMonochrome: true
            )
        )
    ]
}

/// Lightweight zero-copy JSON persistence for user-saved photo presets (`<Application Support>/VeyoPresets/user_presets.json`).
public enum PhotoPresetStore {
    private static var presetsFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("VeyoPresets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("user_presets.json")
    }

    public static func loadUserPresets() -> [PhotoPreset] {
        let url = presetsFileURL
        guard let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PhotoPreset].self, from: data)) ?? []
    }

    public static func loadActiveUserPresets() -> [PhotoPreset] {
        loadUserPresets().filter { !$0.isDeleted }
    }

    public static func saveUserPresets(_ presets: [PhotoPreset]) {
        let url = presetsFileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(presets) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - LAN Sync Preset Conversion & Merge

public struct PhotoPresetMergeResult: Equatable, Sendable {
    public let merged: [PhotoPreset]
    public let addedCount: Int
    public let updatedCount: Int
    public let deletedCount: Int

    public init(merged: [PhotoPreset], addedCount: Int, updatedCount: Int, deletedCount: Int = 0) {
        self.merged = merged
        self.addedCount = addedCount
        self.updatedCount = updatedCount
        self.deletedCount = deletedCount
    }

    public var activePresets: [PhotoPreset] {
        merged.filter { !$0.isDeleted }
    }
}

extension PhotoPreset {
    private static var reservedBuiltInIDs: Set<String> {
        var ids = Set(builtInPresets.map(\.id))
        ids.insert(originalID)
        ids.insert(autoEnhanceID)
        return ids
    }

    private var isProtectedBuiltIn: Bool {
        isBuiltIn || id.hasPrefix("builtin.") || Self.reservedBuiltInIDs.contains(id)
    }

    public func toLANSyncPreset() -> LANSyncPhotoPreset {
        var settings = PhotoGradeSettings()
        settings.applyPresetRecipe(recipe, presetID: nil, intensity: 1.0)
        return LANSyncPhotoPreset(
            id: id,
            name: name,
            category: subtitle.isEmpty ? "自定义" : subtitle,
            updatedAt: updatedAt,
            grade: HandoffPhotoGrade.from(settings),
            isDeleted: isDeleted ? true : nil
        )
    }

    public static func from(_ syncPreset: LANSyncPhotoPreset) -> PhotoPreset {
        let trimmedCategory = syncPreset.category.trimmingCharacters(in: .whitespacesAndNewlines)
        return PhotoPreset(
            id: syncPreset.id,
            name: syncPreset.name,
            subtitle: trimmedCategory.isEmpty ? "自定义" : trimmedCategory,
            isBuiltIn: false,
            recipe: syncPreset.grade.toPhotoPresetRecipe(),
            createdAt: syncPreset.updatedAt,
            updatedAt: syncPreset.updatedAt,
            isDeleted: syncPreset.isDeleted ?? false
        )
    }

    /// Merges only user-defined presets by `id` and `updatedAt`, preserving soft-delete tombstones across devices.
    public static func mergeUserPresets(local: [PhotoPreset], incoming: [PhotoPreset]) -> PhotoPresetMergeResult {
        var result: [PhotoPreset] = local.filter { !$0.isProtectedBuiltIn }
        var indexByID: [String: Int] = [:]
        for (idx, preset) in result.enumerated() {
            indexByID[preset.id] = idx
        }

        var addedCount = 0
        var updatedCount = 0
        var deletedCount = 0

        for remote in incoming where !remote.isProtectedBuiltIn {
            if let existingIdx = indexByID[remote.id] {
                let existing = result[existingIdx]
                let delta = remote.updatedAt.timeIntervalSince(existing.updatedAt)
                if delta > 0.001 {
                    result[existingIdx] = PhotoPreset(
                        id: existing.id,
                        name: remote.name,
                        subtitle: remote.subtitle,
                        isBuiltIn: false,
                        recipe: remote.recipe,
                        createdAt: min(existing.createdAt, remote.createdAt),
                        updatedAt: remote.updatedAt,
                        isDeleted: remote.isDeleted
                    )
                    if !existing.isDeleted && remote.isDeleted {
                        deletedCount += 1
                    } else {
                        updatedCount += 1
                    }
                } else if abs(delta) <= 0.001 && !existing.isDeleted && remote.isDeleted {
                    result[existingIdx].isDeleted = true
                    result[existingIdx].updatedAt = max(existing.updatedAt, remote.updatedAt)
                    deletedCount += 1
                }
            } else {
                indexByID[remote.id] = result.count
                result.append(
                    PhotoPreset(
                        id: remote.id,
                        name: remote.name,
                        subtitle: remote.subtitle,
                        isBuiltIn: false,
                        recipe: remote.recipe,
                        createdAt: remote.createdAt,
                        updatedAt: remote.updatedAt,
                        isDeleted: remote.isDeleted
                    )
                )
                if !remote.isDeleted {
                    addedCount += 1
                }
            }
        }

        return PhotoPresetMergeResult(
            merged: result,
            addedCount: addedCount,
            updatedCount: updatedCount,
            deletedCount: deletedCount
        )
    }

    public static func mergeUserPresets(
        local: [PhotoPreset],
        incomingSyncPresets: [LANSyncPhotoPreset]
    ) -> PhotoPresetMergeResult {
        let converted = incomingSyncPresets.map(PhotoPreset.from)
        return mergeUserPresets(local: local, incoming: converted)
    }
}
