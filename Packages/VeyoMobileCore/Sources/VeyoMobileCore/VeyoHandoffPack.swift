import Foundation

/// Cross-device zero-copy handoff package (`.veyopack`) exported from Veyo Mobile
/// and imported into Veyo Desktop via AirDrop + Finder double-click.
/// Contains only file fingerprints, ratings, and non-destructive grading parameters — never original media.
public struct VeyoHandoffPack: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 3
    public static let fileExtension: String = "veyopack"

    public var schemaVersion: Int
    public var exportedAt: Date
    public var sourceApp: String
    public var projectID: UUID
    public var albumSyncID: UUID?
    public var projectName: String
    public var workflowMode: String
    public var items: [VeyoHandoffItem]

    public var effectiveAlbumSyncID: UUID { albumSyncID ?? projectID }

    public init(
        schemaVersion: Int = VeyoHandoffPack.currentSchemaVersion,
        exportedAt: Date = Date(),
        sourceApp: String = "VeyoMobile",
        projectID: UUID,
        albumSyncID: UUID? = nil,
        projectName: String,
        workflowMode: String,
        items: [VeyoHandoffItem]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.sourceApp = sourceApp
        self.projectID = projectID
        self.albumSyncID = albumSyncID ?? projectID
        self.projectName = projectName
        self.workflowMode = workflowMode
        self.items = items
    }

    public static func build(from project: VeyoProject, sourceDeviceID: String? = nil) -> VeyoHandoffPack {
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
                ratingUpdatedAt: entry.ratingUpdatedAt,
                gradeUpdatedAt: entry.gradeUpdatedAt,
                lastModifiedByDeviceID: entry.lastModifiedByDeviceID ?? sourceDeviceID,
                photoGrade: photoGrade,
                videoGrade: videoGrade
            )
        }

        return VeyoHandoffPack(
            projectID: project.id,
            albumSyncID: project.albumSyncID,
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
    public var ratingUpdatedAt: Date?
    public var gradeUpdatedAt: Date?
    public var lastModifiedByDeviceID: String?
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
        ratingUpdatedAt: Date? = nil,
        gradeUpdatedAt: Date? = nil,
        lastModifiedByDeviceID: String? = nil,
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
        self.ratingUpdatedAt = ratingUpdatedAt
        self.gradeUpdatedAt = gradeUpdatedAt
        self.lastModifiedByDeviceID = lastModifiedByDeviceID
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
    public var liquify: PhotoLiquifySettings? = nil
    public var aiDenoise: PhotoAIDenoiseSettings? = nil
    public var aiStyleModelID: String? = nil

    public static func from(_ settings: PhotoGradeSettings) -> HandoffPhotoGrade {
        let activeMaskCount = settings.masks.filter { $0.isEnabled && !$0.adjustments.isDefault }.count
        let styleID: String? = {
            guard let presetID = settings.activePresetID, presetID.hasPrefix("personal-ai:") else {
                return nil
            }
            let trimmed = String(presetID.dropFirst("personal-ai:".count))
            return trimmed.isEmpty ? nil : trimmed
        }()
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
            maskCount: activeMaskCount,
            liquify: settings.liquify.isDefault ? nil : settings.liquify,
            aiDenoise: settings.aiDenoise.isDefault ? nil : settings.aiDenoise,
            aiStyleModelID: styleID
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
        if let syncedLiquify = liquify {
            settings.liquify = syncedLiquify
        }
        if let syncedDenoise = aiDenoise {
            settings.aiDenoise = syncedDenoise
        }
        if let styleID = aiStyleModelID, !styleID.isEmpty {
            settings.activePresetID = "personal-ai:\(styleID)"
            settings.presetIntensity = 1.0
        }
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
    public var bloom: Double? = nil
    public var grain: Double? = nil
    public var vignette: Double? = nil
    public var denoise: VideoDenoiseSettings? = nil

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
            lookPresetID: grade.hasActiveLook ? grade.lookPresetID : nil,
            bloom: grade.effects.bloom > 0 ? grade.effects.bloom : nil,
            grain: grade.effects.grain > 0 ? grade.effects.grain : nil,
            vignette: abs(grade.effects.vignette) > 1e-4 ? grade.effects.vignette : nil,
            denoise: grade.denoise.isDefault ? nil : grade.denoise
        )
    }
}

// MARK: - Bidirectional Apply (Desktop -> Mobile)

public struct MobileHandoffApplySummary: Equatable, Sendable {
    public let updatedPhotos: Int
    public let updatedVideos: Int
    public let ratingOnlyMerged: Int
    public let conflicts: Int
    public let unmatched: Int

    public init(
        updatedPhotos: Int,
        updatedVideos: Int,
        ratingOnlyMerged: Int = 0,
        conflicts: Int = 0,
        unmatched: Int
    ) {
        self.updatedPhotos = updatedPhotos
        self.updatedVideos = updatedVideos
        self.ratingOnlyMerged = ratingOnlyMerged
        self.conflicts = conflicts
        self.unmatched = unmatched
    }

    public var totalUpdated: Int { updatedPhotos + updatedVideos }
}

public struct LANSyncDiffPreview: Equatable, Sendable {
    public let peerID: String
    public let peerName: String
    public let peerPlatform: LANSyncPlatform
    public let projectID: UUID
    public let projectName: String
    public let pushItemCount: Int
    public let pullItemCount: Int
    public let ratingOnlyPullCount: Int
    public let gradePullCount: Int
    public let conflictCount: Int
    public let localOnlyCount: Int
    public let remoteOnlyCount: Int
    public let remoteHasProject: Bool
    public let sampleConflictFilenames: [String]

    public init(
        peerID: String,
        peerName: String,
        peerPlatform: LANSyncPlatform,
        projectID: UUID,
        projectName: String,
        pushItemCount: Int,
        pullItemCount: Int,
        ratingOnlyPullCount: Int,
        gradePullCount: Int,
        conflictCount: Int,
        localOnlyCount: Int,
        remoteOnlyCount: Int,
        remoteHasProject: Bool,
        sampleConflictFilenames: [String]
    ) {
        self.peerID = peerID
        self.peerName = peerName
        self.peerPlatform = peerPlatform
        self.projectID = projectID
        self.projectName = projectName
        self.pushItemCount = pushItemCount
        self.pullItemCount = pullItemCount
        self.ratingOnlyPullCount = ratingOnlyPullCount
        self.gradePullCount = gradePullCount
        self.conflictCount = conflictCount
        self.localOnlyCount = localOnlyCount
        self.remoteOnlyCount = remoteOnlyCount
        self.remoteHasProject = remoteHasProject
        self.sampleConflictFilenames = sampleConflictFilenames
    }
}

extension VeyoHandoffPack {
    private static let timestampEpsilonSeconds: TimeInterval = 0.5

    private struct FieldMergeDecision {
        let shouldApplyRating: Bool
        let shouldApplyGrade: Bool
        let ratingChanged: Bool
        let gradeChanged: Bool
        let hasRatingConflict: Bool
        let hasGradeConflict: Bool

        var hasAnyConflict: Bool { hasRatingConflict || hasGradeConflict }
        var shouldPushLocal: Bool {
            (ratingChanged && !shouldApplyRating) || (gradeChanged && !shouldApplyGrade)
        }
    }

    private static func matchEntryFileSize(_ entry: ProjectMediaEntry) -> Int64? {
        if case let .fileBookmark(_, _, _, _, size, _) = entry.source {
            return size
        }
        return nil
    }

    private static func findBestCandidate(
        for entry: ProjectMediaEntry,
        in itemsByFilename: [String: [(offset: Int, item: VeyoHandoffItem)]]
    ) -> (offset: Int, item: VeyoHandoffItem)? {
        let key = entry.source.filename.lowercased()
        guard let candidates = itemsByFilename[key], !candidates.isEmpty else { return nil }
        let entrySize = matchEntryFileSize(entry)
        if let entrySize, entrySize > 0,
           let exact = candidates.first(where: { $0.item.fileSizeBytes == entrySize }) {
            return exact
        }
        return candidates[0]
    }

    private static func mappedVideoGrade(
        from incoming: HandoffVideoGrade,
        base: MobileGradeConfiguration
    ) -> MobileGradeConfiguration {
        var next = base
        next.basic.exposure = incoming.exposure
        next.basic.contrast = incoming.contrast
        next.basic.highlights = incoming.highlights
        next.basic.shadows = incoming.shadows
        next.basic.temperature = incoming.temperature
        next.basic.tint = incoming.tint
        next.basic.saturation = incoming.saturation
        if let incomingCurve = incoming.toneCurve {
            next.toneCurve = incomingCurve.toToneCurveSettings()
        }
        if let incomingMixer = incoming.colorMixer {
            next.colorMixer = incomingMixer.toPhotoColorMixerSettings()
        }
        next.effects = VideoEffectsSettings(
            bloom: incoming.bloom ?? 0,
            grain: incoming.grain ?? 0,
            vignette: incoming.vignette ?? 0
        )
        if let incomingDenoise = incoming.denoise {
            next.denoise = incomingDenoise
        }
        return next
    }

    private static func shouldIncomingRatingWin(
        incomingRating: Int,
        incomingItem: VeyoHandoffItem,
        localEntry: ProjectMediaEntry,
        newestWins: Bool
    ) -> Bool {
        let localRating = localEntry.rating
        guard incomingRating != localRating else { return false }
        if !newestWins { return true }

        let eps = timestampEpsilonSeconds
        if let inTime = incomingItem.ratingUpdatedAt, let locTime = localEntry.ratingUpdatedAt {
            return inTime.timeIntervalSince(locTime) > eps
        }
        if let inTime = incomingItem.ratingUpdatedAt, localEntry.ratingUpdatedAt == nil {
            if localRating == 0 { return true }
            guard let locEdited = localEntry.editedAt else { return true }
            return inTime.timeIntervalSince(locEdited) > eps
        }
        // Incoming has no ratingUpdatedAt: safe fill only, never clear local rating.
        if localRating == 0 && incomingRating > 0 {
            return true
        }
        if localRating > 0 && incomingRating > 0 && localEntry.ratingUpdatedAt == nil {
            if let inEdited = incomingItem.editedAt, let locEdited = localEntry.editedAt {
                return inEdited.timeIntervalSince(locEdited) > eps
            }
        }
        return false
    }

    private static func shouldIncomingGradeWin(
        incomingHasGrade: Bool,
        localHasGrade: Bool,
        incomingItem: VeyoHandoffItem,
        localEntry: ProjectMediaEntry,
        newestWins: Bool
    ) -> Bool {
        if !newestWins { return true }

        let eps = timestampEpsilonSeconds
        if let inTime = incomingItem.gradeUpdatedAt, let locTime = localEntry.gradeUpdatedAt {
            return inTime.timeIntervalSince(locTime) > eps
        }
        if let inTime = incomingItem.gradeUpdatedAt, localEntry.gradeUpdatedAt == nil {
            if !localHasGrade { return true }
            guard let locEdited = localEntry.editedAt else { return true }
            return inTime.timeIntervalSince(locEdited) > eps
        }
        // Incoming has no gradeUpdatedAt: safe fill fallback without overwriting local v2 refinement.
        if !localHasGrade && incomingHasGrade {
            return true
        }
        if localHasGrade && !incomingHasGrade {
            return false
        }
        if localHasGrade && incomingHasGrade {
            if localEntry.gradeUpdatedAt != nil {
                return false
            }
            if let inEdited = incomingItem.editedAt, let locEdited = localEntry.editedAt {
                return inEdited.timeIntervalSince(locEdited) > eps
            }
            return false
        }
        return false
    }

    private static func evaluateFieldMerge(
        localEntry: ProjectMediaEntry,
        incomingItem: VeyoHandoffItem,
        newestWins: Bool
    ) -> (
        decision: FieldMergeDecision,
        clampedRating: Int,
        mappedPhotoGrade: PhotoGradeSettings?,
        mappedVideoGrade: MobileGradeConfiguration?
    ) {
        let clampedRating = max(0, min(5, incomingItem.rating))
        let ratingChanged = localEntry.rating != clampedRating
        let hasRatingConflict = ratingChanged && localEntry.rating > 0 && clampedRating > 0
        let applyRating = ratingChanged && shouldIncomingRatingWin(
            incomingRating: clampedRating,
            incomingItem: incomingItem,
            localEntry: localEntry,
            newestWins: newestWins
        )

        var mappedPhoto: PhotoGradeSettings?
        var mappedVideo: MobileGradeConfiguration?
        var gradeChanged = false
        var hasGradeConflict = false
        var applyGrade = false

        if localEntry.assetType == .photo, let incomingPhoto = incomingItem.photoGrade {
            let localBase = localEntry.photoGrade ?? PhotoGradeSettings()
            let mapped = incomingPhoto.toPhotoGradeSettings(base: localBase)
            mappedPhoto = mapped
            gradeChanged = mapped != localBase
            let localHasGrade = localBase.isEdited
            let incomingHasGrade = mapped.isEdited
            hasGradeConflict = gradeChanged && localHasGrade && incomingHasGrade
            applyGrade = gradeChanged && shouldIncomingGradeWin(
                incomingHasGrade: incomingHasGrade,
                localHasGrade: localHasGrade,
                incomingItem: incomingItem,
                localEntry: localEntry,
                newestWins: newestWins
            )
        } else if localEntry.assetType == .video, let incomingVideo = incomingItem.videoGrade {
            let localBase = localEntry.grade
            let mapped = mappedVideoGrade(from: incomingVideo, base: localBase)
            mappedVideo = mapped
            gradeChanged = mapped != localBase
            let localHasGrade = localBase.isEdited
            let incomingHasGrade = mapped.isEdited
            hasGradeConflict = gradeChanged && localHasGrade && incomingHasGrade
            applyGrade = gradeChanged && shouldIncomingGradeWin(
                incomingHasGrade: incomingHasGrade,
                localHasGrade: localHasGrade,
                incomingItem: incomingItem,
                localEntry: localEntry,
                newestWins: newestWins
            )
        }

        return (
            decision: FieldMergeDecision(
                shouldApplyRating: applyRating,
                shouldApplyGrade: applyGrade,
                ratingChanged: ratingChanged,
                gradeChanged: gradeChanged,
                hasRatingConflict: hasRatingConflict,
                hasGradeConflict: hasGradeConflict
            ),
            clampedRating: clampedRating,
            mappedPhotoGrade: mappedPhoto,
            mappedVideoGrade: mappedVideo
        )
    }

    public static func shouldSkipEchoItem(
        lastModifiedByDeviceID: String?,
        localDeviceID: String?
    ) -> Bool {
        guard let incoming = lastModifiedByDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !incoming.isEmpty,
              let local = localDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !local.isEmpty else {
            return false
        }
        return incoming == local
    }

    public static func apply(
        _ pack: VeyoHandoffPack,
        to project: inout VeyoProject,
        newestWins: Bool = true,
        localDeviceID: String? = nil
    ) -> MobileHandoffApplySummary {
        let indexedItems = pack.items.enumerated().map { (offset: $0.offset, item: $0.element) }
        let itemsByFilename = Dictionary(grouping: indexedItems) { $0.item.filename.lowercased() }

        var updatedPhotos = 0
        var updatedVideos = 0
        var ratingOnlyMerged = 0
        var conflicts = 0
        var matchedOffsets = Set<Int>()

        for idx in project.entries.indices {
            guard let candidate = findBestCandidate(for: project.entries[idx], in: itemsByFilename) else {
                continue
            }
            matchedOffsets.insert(candidate.offset)
            let item = candidate.item
            if newestWins && shouldSkipEchoItem(
                lastModifiedByDeviceID: item.lastModifiedByDeviceID,
                localDeviceID: localDeviceID
            ) {
                continue
            }

            let evaluation = evaluateFieldMerge(
                localEntry: project.entries[idx],
                incomingItem: item,
                newestWins: newestWins
            )
            let d = evaluation.decision

            if d.hasAnyConflict {
                conflicts += 1
            }

            var updatedAny = false
            if d.shouldApplyRating {
                project.entries[idx].rating = evaluation.clampedRating
                project.entries[idx].ratingUpdatedAt = item.ratingUpdatedAt ?? item.editedAt ?? pack.exportedAt
                updatedAny = true
            }

            if d.shouldApplyGrade {
                if project.entries[idx].assetType == .photo, let mappedPhoto = evaluation.mappedPhotoGrade {
                    project.entries[idx].photoGrade = mappedPhoto
                    project.entries[idx].gradeUpdatedAt = item.gradeUpdatedAt ?? item.editedAt ?? pack.exportedAt
                    updatedAny = true
                } else if project.entries[idx].assetType == .video, let mappedVideo = evaluation.mappedVideoGrade {
                    project.entries[idx].grade = mappedVideo
                    project.entries[idx].gradeUpdatedAt = item.gradeUpdatedAt ?? item.editedAt ?? pack.exportedAt
                    updatedAny = true
                }
            }

            if updatedAny {
                project.entries[idx].editedAt = [
                    project.entries[idx].ratingUpdatedAt,
                    project.entries[idx].gradeUpdatedAt,
                    project.entries[idx].editedAt
                ].compactMap { $0 }.max()
                if let srcDevice = item.lastModifiedByDeviceID, !srcDevice.isEmpty {
                    project.entries[idx].lastModifiedByDeviceID = srcDevice
                }

                if d.shouldApplyRating && !d.shouldApplyGrade {
                    ratingOnlyMerged += 1
                }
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
        let unmatched = max(0, pack.items.count - matchedOffsets.count)
        return MobileHandoffApplySummary(
            updatedPhotos: updatedPhotos,
            updatedVideos: updatedVideos,
            ratingOnlyMerged: ratingOnlyMerged,
            conflicts: conflicts,
            unmatched: unmatched
        )
    }

    public static func previewDiff(
        localProject: VeyoProject,
        remotePack: VeyoHandoffPack?,
        peerID: String,
        peerName: String,
        peerPlatform: LANSyncPlatform
    ) -> LANSyncDiffPreview {
        guard let remotePack else {
            return LANSyncDiffPreview(
                peerID: peerID,
                peerName: peerName,
                peerPlatform: peerPlatform,
                projectID: localProject.id,
                projectName: localProject.name,
                pushItemCount: localProject.entries.count,
                pullItemCount: 0,
                ratingOnlyPullCount: 0,
                gradePullCount: 0,
                conflictCount: 0,
                localOnlyCount: localProject.entries.count,
                remoteOnlyCount: 0,
                remoteHasProject: false,
                sampleConflictFilenames: []
            )
        }

        let indexedItems = remotePack.items.enumerated().map { (offset: $0.offset, item: $0.element) }
        let itemsByFilename = Dictionary(grouping: indexedItems) { $0.item.filename.lowercased() }

        var matchedOffsets = Set<Int>()
        var localOnlyCount = 0
        var pullItemCount = 0
        var ratingOnlyPullCount = 0
        var gradePullCount = 0
        var pushMatchedCount = 0
        var conflictCount = 0
        var sampleConflictFilenames: [String] = []

        for entry in localProject.entries {
            guard let candidate = findBestCandidate(for: entry, in: itemsByFilename) else {
                localOnlyCount += 1
                continue
            }
            matchedOffsets.insert(candidate.offset)
            let evaluation = evaluateFieldMerge(
                localEntry: entry,
                incomingItem: candidate.item,
                newestWins: true
            )
            let d = evaluation.decision

            if d.shouldApplyRating || d.shouldApplyGrade {
                pullItemCount += 1
                if d.shouldApplyRating && !d.shouldApplyGrade {
                    ratingOnlyPullCount += 1
                }
                if d.shouldApplyGrade {
                    gradePullCount += 1
                }
            }
            if d.shouldPushLocal {
                pushMatchedCount += 1
            }
            if d.hasAnyConflict {
                conflictCount += 1
                if sampleConflictFilenames.count < 5 {
                    sampleConflictFilenames.append(entry.source.filename)
                }
            }
        }

        let remoteOnlyCount = max(0, remotePack.items.count - matchedOffsets.count)
        let pushItemCount = localOnlyCount + pushMatchedCount

        return LANSyncDiffPreview(
            peerID: peerID,
            peerName: peerName,
            peerPlatform: peerPlatform,
            projectID: localProject.id,
            projectName: localProject.name,
            pushItemCount: pushItemCount,
            pullItemCount: pullItemCount,
            ratingOnlyPullCount: ratingOnlyPullCount,
            gradePullCount: gradePullCount,
            conflictCount: conflictCount,
            localOnlyCount: localOnlyCount,
            remoteOnlyCount: remoteOnlyCount,
            remoteHasProject: true,
            sampleConflictFilenames: sampleConflictFilenames
        )
    }
}

