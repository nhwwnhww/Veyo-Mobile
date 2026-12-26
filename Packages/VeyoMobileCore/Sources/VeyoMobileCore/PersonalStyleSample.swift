import Foundation

/// Coarse tonal, histogram, and RAW dynamic-range summary extracted locally before/after editing.
/// Stored as compact numeric vectors (no raw image pixels).
public struct PhotoToneStyleSummary: Codable, Equatable, Hashable, Sendable {
    /// 16-bin normalized luminance histogram (`0...1` per bin).
    public var lumaHistogram16: [Double]
    public var p05: Double
    public var p25: Double
    public var p50: Double
    public var p75: Double
    public var p95: Double
    public var darkRatio: Double
    public var brightRatio: Double
    public var clipHigh: Double
    public var clipLow: Double
    public var meanSaturation: Double
    public var warmthIndex: Double
    /// Normalized 8-band hue distribution matching `HSLColorBand` order.
    public var hueBandWeights8: [Double]
    /// Coarse tonal classification (e.g. "lowKey", "highKey", "dramatic", "overexposed", "underexposed", "balanced").
    public var tonalKeyTag: String
    /// Whether the source file is RAW / DNG / ProRAW with extended highlight/shadow recovery headroom.
    public var isRAWSource: Bool
    /// Estimated highlight/shadow recovery potential in EV (`0.0...4.0`) for over/underexposed RAW scenes.
    public var estimatedRAWHeadroomEV: Double

    public init(
        lumaHistogram16: [Double] = Array(repeating: 0, count: 16),
        p05: Double = 0.05,
        p25: Double = 0.25,
        p50: Double = 0.50,
        p75: Double = 0.75,
        p95: Double = 0.95,
        darkRatio: Double = 0.20,
        brightRatio: Double = 0.20,
        clipHigh: Double = 0.0,
        clipLow: Double = 0.0,
        meanSaturation: Double = 0.25,
        warmthIndex: Double = 0.0,
        hueBandWeights8: [Double] = Array(repeating: 0, count: 8),
        tonalKeyTag: String = "balanced",
        isRAWSource: Bool = false,
        estimatedRAWHeadroomEV: Double = 0.0
    ) {
        self.lumaHistogram16 = lumaHistogram16
        self.p05 = p05
        self.p25 = p25
        self.p50 = p50
        self.p75 = p75
        self.p95 = p95
        self.darkRatio = darkRatio
        self.brightRatio = brightRatio
        self.clipHigh = clipHigh
        self.clipLow = clipLow
        self.meanSaturation = meanSaturation
        self.warmthIndex = warmthIndex
        self.hueBandWeights8 = hueBandWeights8
        self.tonalKeyTag = tonalKeyTag
        self.isRAWSource = isRAWSource
        self.estimatedRAWHeadroomEV = estimatedRAWHeadroomEV
    }
}

/// Content, semantic, time-of-day, and shadow-retention context attached to a local editing sample.
public struct PhotoContentContext: Codable, Equatable, Hashable, Sendable {
    /// Semantic tags such as `portrait`, `landscape`, `closeUp`, `product`, `group`, `sweetPortrait`, `sky`, `night`.
    public var sceneTags: [String]
    public var faceCount: Int
    /// Local capture hour (`0...23`) if EXIF/asset creation time is available.
    public var captureHour: Int?
    /// Coarse time bucket (`dawn`, `daylight`, `goldenHour`, `blueHour`, `night`, `unknown`).
    public var captureTimeBucket: String
    /// Optional emotional / atmospheric style hint (`airy`, `moody`, `warm`, `clean`, `dramatic`, `neutral`).
    public var moodHint: String
    /// Whether the user's final edit deliberately preserves shadow depth rather than lifting shadows heavily.
    public var retainsShadows: Bool

    public init(
        sceneTags: [String] = [],
        faceCount: Int = 0,
        captureHour: Int? = nil,
        captureTimeBucket: String = "unknown",
        moodHint: String = "neutral",
        retainsShadows: Bool = false
    ) {
        self.sceneTags = sceneTags
        self.faceCount = max(0, faceCount)
        self.captureHour = captureHour
        self.captureTimeBucket = captureTimeBucket
        self.moodHint = moodHint
        self.retainsShadows = retainsShadows
    }

    public static func timeBucket(forHour hour: Int?) -> String {
        guard let hour else { return "unknown" }
        switch hour {
        case 5..<7: return "dawn"
        case 7..<16: return "daylight"
        case 16..<19: return "goldenHour"
        case 19..<21: return "blueHour"
        default: return "night"
        }
    }
}

/// Compact numerical vector of the user's color/tone/atmosphere grading parameters.
public struct PersonalStyleGradeVector: Codable, Equatable, Hashable, Sendable {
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
    /// Compact summary of HSL orange (skin tone) adjustments for portrait preference modeling.
    public var orangeHue: Double
    public var orangeSaturation: Double
    public var orangeLuminance: Double

    public init() {
        self.init(from: PhotoGradeSettings())
    }

    public init(from grade: PhotoGradeSettings) {
        self.exposure = grade.exposure
        self.contrast = grade.contrast
        self.highlights = grade.highlights
        self.shadows = grade.shadows
        self.whites = grade.whites
        self.blacks = grade.blacks
        self.temperature = grade.temperature
        self.tint = grade.tint
        self.texture = grade.texture
        self.clarity = grade.clarity
        self.dehaze = grade.dehaze
        self.vibrance = grade.vibrance
        self.saturation = grade.saturation
        self.bloom = grade.bloom
        self.grain = grade.grain
        self.isMonochrome = grade.isMonochrome
        self.orangeHue = grade.colorMixer.orange.hue
        self.orangeSaturation = grade.colorMixer.orange.saturation
        self.orangeLuminance = grade.colorMixer.orange.luminance
    }

    /// Computes L1 parameter distance against another vector to detect secondary tweaks or style divergence.
    public func normalizedDistance(to other: PersonalStyleGradeVector) -> Double {
        let diffs: [Double] = [
            abs(exposure - other.exposure) / 4.0,
            abs(contrast - other.contrast) / 100.0,
            abs(highlights - other.highlights) / 100.0,
            abs(shadows - other.shadows) / 100.0,
            abs(whites - other.whites) / 100.0,
            abs(blacks - other.blacks) / 100.0,
            abs(temperature - other.temperature) / 100.0,
            abs(tint - other.tint) / 100.0,
            abs(texture - other.texture) / 100.0,
            abs(clarity - other.clarity) / 100.0,
            abs(dehaze - other.dehaze) / 100.0,
            abs(vibrance - other.vibrance) / 100.0,
            abs(saturation - other.saturation) / 100.0,
            abs(bloom - other.bloom) / 100.0,
            abs(grain - other.grain) / 100.0,
            isMonochrome == other.isMonochrome ? 0.0 : 1.0,
            abs(orangeHue - other.orangeHue) / 100.0,
            abs(orangeSaturation - other.orangeSaturation) / 100.0,
            abs(orangeLuminance - other.orangeLuminance) / 100.0
        ]
        return diffs.reduce(0, +) / Double(diffs.count)
    }
}

/// Captures numeric portrait beauty / face / body reshaping preference ratios without storing any facial imagery.
public struct PhotoBeautyBodyDelta: Codable, Equatable, Hashable, Sendable {
    public var meanSlimFace: Double
    public var meanJawline: Double
    public var meanEyeEnlarge: Double
    public var meanSlimNose: Double
    public var meanSmallFace: Double
    public var meanSlimWaist: Double
    public var meanSlimLegs: Double
    public var meanElongateLegs: Double
    public var meanSmallHead: Double
    public var manualLiquifyStrokeCount: Int
    public var skinSmoothingProxy: Double

    public static let none = PhotoBeautyBodyDelta()

    public init(
        meanSlimFace: Double = 0,
        meanJawline: Double = 0,
        meanEyeEnlarge: Double = 0,
        meanSlimNose: Double = 0,
        meanSmallFace: Double = 0,
        meanSlimWaist: Double = 0,
        meanSlimLegs: Double = 0,
        meanElongateLegs: Double = 0,
        meanSmallHead: Double = 0,
        manualLiquifyStrokeCount: Int = 0,
        skinSmoothingProxy: Double = 0
    ) {
        self.meanSlimFace = meanSlimFace
        self.meanJawline = meanJawline
        self.meanEyeEnlarge = meanEyeEnlarge
        self.meanSlimNose = meanSlimNose
        self.meanSmallFace = meanSmallFace
        self.meanSlimWaist = meanSlimWaist
        self.meanSlimLegs = meanSlimLegs
        self.meanElongateLegs = meanElongateLegs
        self.meanSmallHead = meanSmallHead
        self.manualLiquifyStrokeCount = manualLiquifyStrokeCount
        self.skinSmoothingProxy = skinSmoothingProxy
    }

    public init(from grade: PhotoGradeSettings) {
        let faces = grade.liquify.faceAdjustments
        let bodies = grade.liquify.bodyAdjustments

        func avg(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 0 }
            return values.reduce(0, +) / Double(values.count)
        }

        self.meanSlimFace = avg(faces.map(\.slimFace))
        self.meanJawline = avg(faces.map(\.jawline))
        self.meanEyeEnlarge = avg(faces.map(\.eyeEnlarge))
        self.meanSlimNose = avg(faces.map(\.slimNose))
        self.meanSmallFace = avg(faces.map(\.smallFace))

        self.meanSlimWaist = avg(bodies.map(\.slimWaist))
        self.meanSlimLegs = avg(bodies.map(\.slimLegs))
        self.meanElongateLegs = avg(bodies.map(\.elongateLegs))
        self.meanSmallHead = avg(bodies.map(\.smallHead))

        self.manualLiquifyStrokeCount = grade.liquify.strokes.count
        // Negative texture/clarity on portraits serves as a lightweight skin-smoothing preference signal.
        self.skinSmoothingProxy = max(0, -min(0, grade.texture) * 0.65 - min(0, grade.clarity) * 0.35)
    }

    public var hasActivePreferences: Bool {
        meanSlimFace > 0.1 ||
        meanJawline > 0.1 ||
        meanEyeEnlarge > 0.1 ||
        meanSlimNose > 0.1 ||
        meanSmallFace > 0.1 ||
        meanSlimWaist > 0.1 ||
        meanSlimLegs > 0.1 ||
        meanElongateLegs > 0.1 ||
        meanSmallHead > 0.1 ||
        manualLiquifyStrokeCount > 0 ||
        skinSmoothingProxy > 1.0
    }
}

/// Implicit closed-loop learning label distinguishing manual edits, accepted AI recommendations, and secondary tweaks.
public enum PersonalStyleFeedbackKind: String, Codable, Equatable, Hashable, Sendable {
    /// User edited the photo manually (cold-start & ongoing preference data).
    case manualEdit
    /// User applied an AI recommendation and exported/left with no further edits (implicit positive confirmation).
    case aiAcceptedWithoutChanges
    /// User applied an AI recommendation and then made secondary tweaks (residual correction target).
    case aiSecondaryTweak
}

/// A single local-only training sample written to `style_samples.jsonl` (zero raw pixels, zero PII).
public struct PersonalStyleSample: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let capturedAt: Date
    /// Opaque local identifier for deduplicating repeated exports of the same photo.
    public let assetKey: String
    public let beforeTone: PhotoToneStyleSummary
    public let afterTone: PhotoToneStyleSummary?
    public let contentContext: PhotoContentContext
    public let appliedPresetID: String?
    public let finalGrade: PersonalStyleGradeVector
    public let aiInitialGrade: PersonalStyleGradeVector?
    public let beautyBodyPreference: PhotoBeautyBodyDelta
    public let feedbackKind: PersonalStyleFeedbackKind

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        assetKey: String,
        beforeTone: PhotoToneStyleSummary,
        afterTone: PhotoToneStyleSummary? = nil,
        contentContext: PhotoContentContext,
        appliedPresetID: String? = nil,
        finalGrade: PersonalStyleGradeVector,
        aiInitialGrade: PersonalStyleGradeVector? = nil,
        beautyBodyPreference: PhotoBeautyBodyDelta = .none,
        feedbackKind: PersonalStyleFeedbackKind
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.assetKey = assetKey
        self.beforeTone = beforeTone
        self.afterTone = afterTone
        self.contentContext = contentContext
        self.appliedPresetID = appliedPresetID
        self.finalGrade = finalGrade
        self.aiInitialGrade = aiInitialGrade
        self.beautyBodyPreference = beautyBodyPreference
        self.feedbackKind = feedbackKind
    }
}

/// Aggregated counters displayed in the AI Privacy & Training Governance sheet.
public struct PersonalStyleDatasetStats: Equatable, Hashable, Sendable {
    public var totalSamples: Int
    public var manualEditCount: Int
    public var aiAcceptedCount: Int
    public var aiSecondaryTweakCount: Int
    public var beautyBodySampleCount: Int
    public var rawSampleCount: Int
    public var fileSizeBytes: Int64
    public var lastCapturedAt: Date?

    public static let empty = PersonalStyleDatasetStats()

    public init(
        totalSamples: Int = 0,
        manualEditCount: Int = 0,
        aiAcceptedCount: Int = 0,
        aiSecondaryTweakCount: Int = 0,
        beautyBodySampleCount: Int = 0,
        rawSampleCount: Int = 0,
        fileSizeBytes: Int64 = 0,
        lastCapturedAt: Date? = nil
    ) {
        self.totalSamples = totalSamples
        self.manualEditCount = manualEditCount
        self.aiAcceptedCount = aiAcceptedCount
        self.aiSecondaryTweakCount = aiSecondaryTweakCount
        self.beautyBodySampleCount = beautyBodySampleCount
        self.rawSampleCount = rawSampleCount
        self.fileSizeBytes = fileSizeBytes
        self.lastCapturedAt = lastCapturedAt
    }
}

/// Errors thrown when attempting to record samples without explicit privacy consent.
public enum PersonalStyleStoreError: Error, LocalizedError, Equatable, Sendable {
    case consentNotGranted

    public var errorDescription: String? {
        switch self {
        case .consentNotGranted:
            return "未获得本地个性化 AI 训练授权，已拦截样本写入。"
        }
    }
}

/// Local-only JSONL sample repository strictly gated by `LocalPrivacyPolicy`.
public final class PersonalStyleSampleStore: @unchecked Sendable {
    public static let filename = "style_samples.jsonl"

    public let fileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let baseDir: URL
        if let directoryURL {
            baseDir = directoryURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            baseDir = appSupport.appendingPathComponent("VeyoPersonalAI", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent(Self.filename, isDirectory: false)
    }

    /// Appends a single training sample if and only if `policy.canPerform(.localStyleTraining)` is true.
    public func append(_ sample: PersonalStyleSample, policy: LocalPrivacyPolicy) throws {
        guard policy.canPerform(.localStyleTraining) else {
            throw PersonalStyleStoreError.consentNotGranted
        }

        lock.lock()
        defer { lock.unlock() }

        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var lineData = try encoder.encode(sample)
        lineData.append(0x0A) // newline

        if fileManager.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
        } else {
            try lineData.write(to: fileURL, options: [.atomic])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = fileURL
            try? mutableURL.setResourceValues(values)
        }
    }

    public func loadAll() -> [PersonalStyleSample] {
        lock.lock()
        defer { lock.unlock() }

        guard fileManager.fileExists(atPath: fileURL.path),
              let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var results: [PersonalStyleSample] = []
        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let sample = try? decoder.decode(PersonalStyleSample.self, from: data) else {
                continue
            }
            results.append(sample)
        }
        return results
    }

    public func computeStats() -> PersonalStyleDatasetStats {
        let samples = loadAll()
        var stats = PersonalStyleDatasetStats()
        stats.totalSamples = samples.count

        for sample in samples {
            switch sample.feedbackKind {
            case .manualEdit: stats.manualEditCount += 1
            case .aiAcceptedWithoutChanges: stats.aiAcceptedCount += 1
            case .aiSecondaryTweak: stats.aiSecondaryTweakCount += 1
            }
            if sample.beautyBodyPreference.hasActivePreferences {
                stats.beautyBodySampleCount += 1
            }
            if sample.beforeTone.isRAWSource {
                stats.rawSampleCount += 1
            }
            if let last = stats.lastCapturedAt {
                if sample.capturedAt > last { stats.lastCapturedAt = sample.capturedAt }
            } else {
                stats.lastCapturedAt = sample.capturedAt
            }
        }

        if let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? NSNumber {
            stats.fileSizeBytes = size.int64Value
        }
        return stats
    }

    public func clearAll() throws {
        lock.lock()
        defer { lock.unlock() }
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
    }
}
