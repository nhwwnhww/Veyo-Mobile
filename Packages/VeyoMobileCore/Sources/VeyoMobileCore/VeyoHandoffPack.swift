import Foundation

/// Cross-device zero-copy handoff package (`.veyopack`) exported from Veyo Mobile
/// and imported into Veyo Desktop via AirDrop + Finder double-click.
/// Contains only file fingerprints, ratings, and non-destructive grading parameters — never original media.
public struct VeyoHandoffPack: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 1
    public static let fileExtension: String = "veyopack"

    public var schemaVersion: Int
    public var exportedAt: Date
    public var sourceApp: String
    public var projectID: UUID
    public var projectName: String
    public var workflowMode: String
    public var items: [VeyoHandoffItem]

    public init(
        schemaVersion: Int = VeyoHandoffPack.currentSchemaVersion,
        exportedAt: Date = Date(),
        sourceApp: String = "VeyoMobile",
        projectID: UUID,
        projectName: String,
        workflowMode: String,
        items: [VeyoHandoffItem]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.sourceApp = sourceApp
        self.projectID = projectID
        self.projectName = projectName
        self.workflowMode = workflowMode
        self.items = items
    }

    public static func build(from project: VeyoProject) -> VeyoHandoffPack {
        let items = project.entries.map { entry -> VeyoHandoffItem in
            let filename: String
            let relativePath: String?
            let fileSizeBytes: Int64?

            switch entry.source {
            case let .fileBookmark(_, _, name, relPath, sizeBytes, _):
                filename = name
                relativePath = relPath
                fileSizeBytes = sizeBytes
            case let .photoLibrary(_, name):
                filename = name
                relativePath = nil
                fileSizeBytes = nil
            }

            let photoGrade: HandoffPhotoGrade? = (entry.assetType == .photo)
                ? entry.photoGrade.map(HandoffPhotoGrade.from)
                : nil
            let videoGrade: HandoffVideoGrade? = (entry.assetType == .video)
                ? HandoffVideoGrade.from(entry.grade)
                : nil

            return VeyoHandoffItem(
                assetType: entry.assetType.rawValue,
                filename: filename,
                relativePath: relativePath,
                fileSizeBytes: fileSizeBytes,
                rating: entry.rating,
                isEdited: entry.isEdited,
                editedAt: entry.editedAt,
                photoGrade: photoGrade,
                videoGrade: videoGrade
            )
        }

        return VeyoHandoffPack(
            projectID: project.id,
            projectName: project.name,
            workflowMode: project.workflowMode.rawValue,
            items: items
        )
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func suggestedFilename(for projectName: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = projectName
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "VeyoProject" : cleaned
        return "\(base).\(fileExtension)"
    }

    /// Writes the serialized `.veyopack` file into a temporary directory ready for AirDrop / Share Sheet.
    public static func writeTemporaryFile(for project: VeyoProject) throws -> (url: URL, pack: VeyoHandoffPack, byteCount: Int) {
        let pack = build(from: project)
        let data = try pack.encodeJSON()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoHandoff", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(suggestedFilename(for: project.name))
        try data.write(to: fileURL, options: [.atomic])
        return (fileURL, pack, data.count)
    }
}

public struct VeyoHandoffItem: Codable, Equatable, Sendable {
    public var assetType: String
    public var filename: String
    public var relativePath: String?
    public var fileSizeBytes: Int64?
    public var rating: Int
    public var isEdited: Bool
    public var editedAt: Date?
    public var photoGrade: HandoffPhotoGrade?
    public var videoGrade: HandoffVideoGrade?

    public init(
        assetType: String,
        filename: String,
        relativePath: String?,
        fileSizeBytes: Int64?,
        rating: Int,
        isEdited: Bool,
        editedAt: Date? = nil,
        photoGrade: HandoffPhotoGrade?,
        videoGrade: HandoffVideoGrade?
    ) {
        self.assetType = assetType
        self.filename = filename
        self.relativePath = relativePath
        self.fileSizeBytes = fileSizeBytes
        self.rating = min(max(rating, 0), 5)
        self.isEdited = isEdited
        self.editedAt = editedAt
        self.photoGrade = photoGrade
        self.videoGrade = videoGrade
    }
}

public struct HandoffCurvePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct HandoffToneCurve: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var refineSaturation: Double
    public var rgb: [HandoffCurvePoint]
    public var red: [HandoffCurvePoint]
    public var green: [HandoffCurvePoint]
    public var blue: [HandoffCurvePoint]

    public static func from(_ curve: ToneCurveSettings) -> HandoffToneCurve {
        HandoffToneCurve(
            isEnabled: curve.isEnabled,
            refineSaturation: curve.refineSaturation,
            rgb: curve.rgb.map { HandoffCurvePoint(x: $0.x, y: $0.y) },
            red: curve.red.map { HandoffCurvePoint(x: $0.x, y: $0.y) },
            green: curve.green.map { HandoffCurvePoint(x: $0.x, y: $0.y) },
            blue: curve.blue.map { HandoffCurvePoint(x: $0.x, y: $0.y) }
        )
    }

    public func toToneCurveSettings() -> ToneCurveSettings {
        ToneCurveSettings(
            rgb: rgb.map { ToneCurvePoint(x: $0.x, y: $0.y) },
            red: red.map { ToneCurvePoint(x: $0.x, y: $0.y) },
            green: green.map { ToneCurvePoint(x: $0.x, y: $0.y) },
            blue: blue.map { ToneCurvePoint(x: $0.x, y: $0.y) },
            refineSaturation: refineSaturation,
            isEnabled: isEnabled
        )
    }
}

public struct HandoffHSLBand: Codable, Equatable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double

    public static func from(_ adj: HSLBandAdjustment) -> HandoffHSLBand {
        HandoffHSLBand(hue: adj.hue, saturation: adj.saturation, luminance: adj.luminance)
    }

    public func toHSLBandAdjustment() -> HSLBandAdjustment {
        HSLBandAdjustment(hue: hue, saturation: saturation, luminance: luminance)
    }
}

public struct HandoffColorMixer: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var red: HandoffHSLBand
    public var orange: HandoffHSLBand
    public var yellow: HandoffHSLBand
    public var green: HandoffHSLBand
    public var aqua: HandoffHSLBand
    public var blue: HandoffHSLBand
    public var purple: HandoffHSLBand
    public var magenta: HandoffHSLBand

    public static func from(_ mixer: PhotoColorMixerSettings) -> HandoffColorMixer {
        HandoffColorMixer(
            isEnabled: mixer.isEnabled,
            red: .from(mixer.red),
            orange: .from(mixer.orange),
            yellow: .from(mixer.yellow),
            green: .from(mixer.green),
            aqua: .from(mixer.aqua),
            blue: .from(mixer.blue),
            purple: .from(mixer.purple),
            magenta: .from(mixer.magenta)
        )
    }

    public func toPhotoColorMixerSettings() -> PhotoColorMixerSettings {
        PhotoColorMixerSettings(
            red: red.toHSLBandAdjustment(),
            orange: orange.toHSLBandAdjustment(),
            yellow: yellow.toHSLBandAdjustment(),
            green: green.toHSLBandAdjustment(),
            aqua: aqua.toHSLBandAdjustment(),
            blue: blue.toHSLBandAdjustment(),
            purple: purple.toHSLBandAdjustment(),
            magenta: magenta.toHSLBandAdjustment(),
            isEnabled: isEnabled
        )
    }
}

public struct HandoffPointColorSwatch: Codable, Equatable, Sendable {
    public var sourceR: Double
    public var sourceG: Double
    public var sourceB: Double
    public var sourceHue: Double
    public var sourceSaturation: Double
    public var sourceLuminance: Double
    public var hueShift: Double
    public var saturationShift: Double
    public var luminanceShift: Double
    public var range: Double

    public static func from(_ swatch: PhotoPointColorSwatch) -> HandoffPointColorSwatch {
        let rgb = swatch.sampledColorHSL.toRGB()
        return HandoffPointColorSwatch(
            sourceR: rgb.r,
            sourceG: rgb.g,
            sourceB: rgb.b,
            sourceHue: swatch.sampledColorHSL.h,
            sourceSaturation: swatch.sampledColorHSL.s,
            sourceLuminance: swatch.sampledColorHSL.l,
            hueShift: swatch.hueShift,
            saturationShift: swatch.saturationShift,
            luminanceShift: swatch.luminanceShift,
            range: swatch.range
        )
    }
}

public struct HandoffPointColor: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var swatches: [HandoffPointColorSwatch]

    public static func from(_ pc: PhotoPointColorSettings) -> HandoffPointColor {
        HandoffPointColor(
            isEnabled: pc.isEnabled,
            swatches: pc.swatches.map(HandoffPointColorSwatch.from)
        )
    }

    public func toPhotoPointColorSettings() -> PhotoPointColorSettings {
        PhotoPointColorSettings(
            swatches: swatches.map { swatch in
                PhotoPointColorSwatch(
                    sampledColorHSL: PhotoHSLColor(
                        h: swatch.sourceHue,
                        s: swatch.sourceSaturation,
                        l: swatch.sourceLuminance
                    ),
                    hueShift: swatch.hueShift,
                    saturationShift: swatch.saturationShift,
                    luminanceShift: swatch.luminanceShift,
                    range: swatch.range
                )
            },
            isEnabled: isEnabled
        )
    }
}

public struct HandoffPhotoGrade: Codable, Equatable, Sendable {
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
    public var bloom: Double
    public var grain: Double
    public var isMonochrome: Bool
    public var cropX: Double
    public var cropY: Double
    public var cropWidth: Double
    public var cropHeight: Double
    public var cropAspect: String
    public var rotationQuarterTurns: Int
    public var toneCurve: HandoffToneCurve?
    public var colorMixer: HandoffColorMixer?
    public var pointColor: HandoffPointColor?
    public var maskCount: Int

    public static func from(_ settings: PhotoGradeSettings) -> HandoffPhotoGrade {
        let activeMaskCount = settings.masks.filter { $0.isEnabled && !$0.adjustments.isDefault }.count
        return HandoffPhotoGrade(
            exposure: settings.exposure,
            contrast: settings.contrast,
            highlights: settings.highlights,
            shadows: settings.shadows,
            whites: settings.whites,
            blacks: settings.blacks,
            temperature: settings.temperature,
            tint: settings.tint,
            texture: settings.texture,
            clarity: settings.clarity,
            dehaze: settings.dehaze,
            vibrance: settings.vibrance,
            saturation: settings.saturation,
            bloom: settings.bloom,
            grain: settings.grain,
            isMonochrome: settings.isMonochrome,
            cropX: settings.crop.x,
            cropY: settings.crop.y,
            cropWidth: settings.crop.width,
            cropHeight: settings.crop.height,
            cropAspect: settings.cropAspect.rawValue,
            rotationQuarterTurns: settings.rotationQuarterTurns,
            toneCurve: settings.toneCurve.isDefault ? nil : .from(settings.toneCurve),
            colorMixer: settings.colorMixer.isDefault ? nil : .from(settings.colorMixer),
            pointColor: settings.pointColor.isDefault ? nil : .from(settings.pointColor),
            maskCount: activeMaskCount
        )
    }

    public func toPhotoPresetRecipe() -> PhotoPresetRecipe {
        PhotoPresetRecipe(
            exposure: exposure,
            contrast: contrast,
            highlights: highlights,
            shadows: shadows,
            whites: whites,
            blacks: blacks,
            temperature: temperature,
            tint: tint,
            texture: texture,
            clarity: clarity,
            dehaze: dehaze,
            vibrance: vibrance,
            saturation: saturation,
            toneCurve: toneCurve?.toToneCurveSettings() ?? .default,
            colorMixer: colorMixer?.toPhotoColorMixerSettings() ?? .default,
            pointColor: pointColor?.toPhotoPointColorSettings() ?? .default,
            bloom: bloom,
            grain: grain,
            isMonochrome: isMonochrome
        )
    }

    public func toPhotoGradeSettings(base: PhotoGradeSettings = PhotoGradeSettings()) -> PhotoGradeSettings {
        var settings = base
        settings.exposure = exposure
        settings.contrast = contrast
        settings.highlights = highlights
        settings.shadows = shadows
        settings.whites = whites
        settings.blacks = blacks
        settings.temperature = temperature
        settings.tint = tint
        settings.texture = texture
        settings.clarity = clarity
        settings.dehaze = dehaze
        settings.vibrance = vibrance
        settings.saturation = saturation
        settings.bloom = min(max(bloom, 0.0), 100.0)
        settings.grain = min(max(grain, 0.0), 100.0)
        settings.isMonochrome = isMonochrome
        settings.toneCurve = toneCurve?.toToneCurveSettings() ?? .default
        settings.colorMixer = colorMixer?.toPhotoColorMixerSettings() ?? .default
        settings.pointColor = pointColor?.toPhotoPointColorSettings() ?? .default
        settings.crop = (cropWidth > 0 && cropHeight > 0)
            ? NormalizedCropRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight)
            : .full
        settings.cropAspect = PhotoCropAspectRatio(rawValue: cropAspect) ?? .free
        settings.rotationQuarterTurns = ((rotationQuarterTurns % 4) + 4) % 4
        return settings
    }
}

public struct HandoffVideoGrade: Codable, Equatable, Sendable {
    public var inputProfile: String
    public var toneMapping: String
    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var temperature: Double
    public var tint: Double
    public var saturation: Double
    public var toneCurve: HandoffToneCurve?
    public var colorMixer: HandoffColorMixer?
    public var trimStartSeconds: Double
    public var trimEndSeconds: Double?
    public var lookPresetID: String?

    public static func from(_ grade: MobileGradeConfiguration) -> HandoffVideoGrade {
        HandoffVideoGrade(
            inputProfile: grade.inputProfile.rawValue,
            toneMapping: grade.toneMapping.rawValue,
            exposure: grade.basic.exposure,
            contrast: grade.basic.contrast,
            highlights: grade.basic.highlights,
            shadows: grade.basic.shadows,
            temperature: grade.basic.temperature,
            tint: grade.basic.tint,
            saturation: grade.basic.saturation,
            toneCurve: grade.toneCurve.isDefault ? nil : .from(grade.toneCurve),
            colorMixer: grade.colorMixer.isDefault ? nil : .from(grade.colorMixer),
            trimStartSeconds: grade.trimRange.startSeconds,
            trimEndSeconds: grade.trimRange.endSeconds,
            lookPresetID: grade.hasActiveLook ? grade.lookPresetID : nil
        )
    }
}

// MARK: - Bidirectional Apply (Desktop -> Mobile)

public struct MobileHandoffApplySummary: Equatable, Sendable {
    public let updatedPhotos: Int
    public let updatedVideos: Int
    public let unmatched: Int

    public var totalUpdated: Int { updatedPhotos + updatedVideos }
}

extension VeyoHandoffPack {
    private static func shouldIncomingWin(
        incoming: VeyoHandoffItem,
        incomingExportedAt: Date,
        localIsEdited: Bool,
        localEditedAt: Date?
    ) -> Bool {
        let incomingHasEdits = incoming.isEdited || incoming.rating > 0
        if !incomingHasEdits && localIsEdited {
            if let inDate = incoming.editedAt, let locDate = localEditedAt {
                return inDate.timeIntervalSince(locDate) > 0.5
            }
            return false
        }
        if !localIsEdited && incomingHasEdits {
            return true
        }
        if let inDate = incoming.editedAt, let locDate = localEditedAt {
            return inDate.timeIntervalSince(locDate) > 0.5
        }
        if incoming.editedAt != nil && localEditedAt == nil {
            return true
        }
        if incoming.editedAt == nil && localEditedAt != nil {
            return false
        }
        return incomingHasEdits && incomingExportedAt > (localEditedAt ?? .distantPast)
    }

    public static func apply(
        _ pack: VeyoHandoffPack,
        to project: inout VeyoProject,
        newestWins: Bool = true
    ) -> MobileHandoffApplySummary {
        let itemsByFilename = Dictionary(grouping: pack.items) { $0.filename.lowercased() }

        var updatedPhotos = 0
        var updatedVideos = 0
        var matchedCount = 0

        for idx in project.entries.indices {
            let key = project.entries[idx].source.filename.lowercased()
            guard let candidates = itemsByFilename[key], !candidates.isEmpty else { continue }

            let entrySize: Int64? = {
                if case let .fileBookmark(_, _, _, _, size, _) = project.entries[idx].source {
                    return size
                }
                return nil
            }()
            let item: VeyoHandoffItem = {
                if let entrySize, entrySize > 0,
                   let exact = candidates.first(where: { $0.fileSizeBytes == entrySize }) {
                    return exact
                }
                return candidates[0]
            }()

            matchedCount += 1
            let localIsEdited = project.entries[idx].isEdited || project.entries[idx].rating > 0
            if newestWins,
               !shouldIncomingWin(
                   incoming: item,
                   incomingExportedAt: pack.exportedAt,
                   localIsEdited: localIsEdited,
                   localEditedAt: project.entries[idx].editedAt
               ) {
                continue
            }

            let syncedTimestamp = item.editedAt ?? pack.exportedAt
            var changed = false
            let clampedRating = max(0, min(5, item.rating))
            if project.entries[idx].rating != clampedRating {
                project.entries[idx].rating = clampedRating
                changed = true
            }
            if project.entries[idx].assetType == .photo, let incoming = item.photoGrade {
                let base = project.entries[idx].photoGrade ?? PhotoGradeSettings()
                let mapped = incoming.toPhotoGradeSettings(base: base)
                if mapped != project.entries[idx].photoGrade {
                    project.entries[idx].photoGrade = mapped
                    changed = true
                }
                if changed {
                    project.entries[idx].editedAt = syncedTimestamp
                    updatedPhotos += 1
                }
            } else if project.entries[idx].assetType == .video, let incoming = item.videoGrade {
                var newBasic = project.entries[idx].grade.basic
                newBasic.exposure = incoming.exposure
                newBasic.contrast = incoming.contrast
                newBasic.highlights = incoming.highlights
                newBasic.shadows = incoming.shadows
                newBasic.temperature = incoming.temperature
                newBasic.tint = incoming.tint
                newBasic.saturation = incoming.saturation
                if newBasic != project.entries[idx].grade.basic {
                    project.entries[idx].grade.basic = newBasic
                    changed = true
                }
                if changed {
                    project.entries[idx].editedAt = syncedTimestamp
                    updatedVideos += 1
                }
            } else if changed {
                project.entries[idx].editedAt = syncedTimestamp
                if project.entries[idx].assetType == .photo {
                    updatedPhotos += 1
                } else {
                    updatedVideos += 1
                }
            }
        }

        if updatedPhotos > 0 || updatedVideos > 0 {
            project.updatedAt = Date()
        }
        let unmatched = max(0, pack.items.count - matchedCount)
        return MobileHandoffApplySummary(
            updatedPhotos: updatedPhotos,
            updatedVideos: updatedVideos,
            unmatched: unmatched
        )
    }
}

