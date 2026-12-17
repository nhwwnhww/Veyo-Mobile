import Foundation

/// Output video codec for mobile Rec.709 MP4 export.
public enum ExportVideoCodec: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case hevc8Bit
    case h264

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hevc8Bit: "HEVC (H.265 8-bit)"
        case .h264: "H.264 (通用兼容)"
        }
    }

    public var shortName: String {
        switch self {
        case .hevc8Bit: "HEVC"
        case .h264: "H.264"
        }
    }
}

/// Output resolution preset for mobile MP4 export.
public enum ExportResolution: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case original
    case uhd4K
    case hd1080p

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "原分辨率"
        case .uhd4K: "4K (3840×2160)"
        case .hd1080p: "1080p (1920×1080)"
        }
    }

    public var shortName: String {
        switch self {
        case .original: "原分辨率"
        case .uhd4K: "4K"
        case .hd1080p: "1080p"
        }
    }

    /// Computes even-aligned output dimensions preserving source aspect ratio.
    public func resolvedDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let safeW = max(2, sourceWidth - (sourceWidth % 2))
        let safeH = max(2, sourceHeight - (sourceHeight % 2))
        let targetLongEdge: Int
        switch self {
        case .original:
            return (safeW, safeH)
        case .uhd4K:
            targetLongEdge = 3840
        case .hd1080p:
            targetLongEdge = 1920
        }

        let isPortrait = safeH > safeW
        let aspect = Double(safeW) / Double(safeH)
        let rawW: Int
        let rawH: Int
        if isPortrait {
            rawH = targetLongEdge
            rawW = Int((Double(targetLongEdge) * aspect).rounded())
        } else {
            rawW = targetLongEdge
            rawH = Int((Double(targetLongEdge) / max(aspect, 0.01)).rounded())
        }
        return (max(2, rawW - (rawW % 2)), max(2, rawH - (rawH % 2)))
    }
}

/// Bitrate quality tier for mobile MP4 export.
public enum ExportVideoQuality: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case high
    case standard
    case compact

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .high: "高画质"
        case .standard: "标准"
        case .compact: "轻量"
        }
    }

    public var bitrateFactor: Double {
        switch self {
        case .high: 1.0
        case .standard: 0.65
        case .compact: 0.38
        }
    }

    public var minBitrate: Int {
        switch self {
        case .high: 14_000_000
        case .standard: 8_000_000
        case .compact: 4_500_000
        }
    }

    public var maxBitrate: Int {
        switch self {
        case .high: 80_000_000
        case .standard: 45_000_000
        case .compact: 20_000_000
        }
    }
    public func targetBitrate(width: Int, height: Int, fps: Double, codec: ExportVideoCodec) -> Int {
        let base4K: Double
        let base1080: Double
        switch self {
        case .high:
            base4K = 45_000_000
            base1080 = 18_000_000
        case .standard:
            base4K = 25_000_000
            base1080 = 10_000_000
        case .compact:
            base4K = 14_000_000
            base1080 = 6_000_000
        }
        let pixels = Double(max(2, width) * max(2, height))
        let p1080 = 1920.0 * 1080.0
        let p4K = 3840.0 * 2160.0
        let t = min(max((pixels - p1080) / (p4K - p1080), 0.0), 1.25)
        let resBitrate = base1080 + (base4K - base1080) * t
        let fpsScale = fps > 35.0 ? min(1.35, fps / 30.0) : 1.0
        let codecScale = (codec == .hevc8Bit) ? 0.90 : 1.0
        let raw = Int((resBitrate * fpsScale * codecScale).rounded())
        return max(minBitrate, min(maxBitrate, raw))
    }
}

/// Output frame rate option for mobile MP4 export.
public enum ExportVideoFrameRate: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case original
    case fps30
    case fps24

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "保持原帧率"
        case .fps30: "30 fps"
        case .fps24: "24 fps"
        }
    }

    public var shortName: String {
        switch self {
        case .original: "原帧率"
        case .fps30: "30 fps"
        case .fps24: "24 fps"
        }
    }

    public var targetFPS: Double? {
        switch self {
        case .original: nil
        case .fps30: 30.0
        case .fps24: 24.0
        }
    }
}

/// Configuration for a single-clip mobile MP4 export job.
public struct ExportPreset: Codable, Equatable, Hashable, Sendable {
    public var codec: ExportVideoCodec
    public var resolution: ExportResolution
    public var quality: ExportVideoQuality
    public var frameRate: ExportVideoFrameRate
    public var includeAudio: Bool

    public static let `default` = ExportPreset()

    public init(
        codec: ExportVideoCodec = .hevc8Bit,
        resolution: ExportResolution = .original,
        quality: ExportVideoQuality = .high,
        frameRate: ExportVideoFrameRate = .original,
        includeAudio: Bool = true
    ) {
        self.codec = codec
        self.resolution = resolution
        self.quality = quality
        self.frameRate = frameRate
        self.includeAudio = includeAudio
    }

    private enum CodingKeys: String, CodingKey {
        case codec, resolution, quality, frameRate, includeAudio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.codec = try container.decodeIfPresent(ExportVideoCodec.self, forKey: .codec) ?? .hevc8Bit
        self.resolution = try container.decodeIfPresent(ExportResolution.self, forKey: .resolution) ?? .original
        self.quality = try container.decodeIfPresent(ExportVideoQuality.self, forKey: .quality) ?? .high
        self.frameRate = try container.decodeIfPresent(ExportVideoFrameRate.self, forKey: .frameRate) ?? .original
        self.includeAudio = try container.decodeIfPresent(Bool.self, forKey: .includeAudio) ?? true
    }
}

/// Max long-edge dimension cap for still photo export (never upscales smaller originals).
public enum PhotoExportDimensionLimit: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case original
    case px4096
    case px2560
    case px2048

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: "原始尺寸"
        case .px4096: "长边 4096px"
        case .px2560: "长边 2560px"
        case .px2048: "长边 2048px"
        }
    }

    public var shortLabel: String {
        switch self {
        case .original: "原始尺寸"
        case .px4096: "4096px"
        case .px2560: "2560px"
        case .px2048: "2048px"
        }
    }

    public var maxLongEdge: Int? {
        switch self {
        case .original: nil
        case .px4096: 4096
        case .px2560: 2560
        case .px2048: 2048
        }
    }

    public func resolvedDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let w = max(1, sourceWidth)
        let h = max(1, sourceHeight)
        guard let cap = maxLongEdge else { return (w, h) }
        let longEdge = max(w, h)
        guard longEdge > cap else { return (w, h) }
        let scale = Double(cap) / Double(longEdge)
        return (
            max(1, Int((Double(w) * scale).rounded())),
            max(1, Int((Double(h) * scale).rounded()))
        )
    }
}

/// Output ICC color space for still photo export.
public enum PhotoExportColorSpace: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case displayP3
    case sRGB

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .displayP3: "Display P3"
        case .sRGB: "sRGB"
        }
    }
}

/// Built-in quick export preset kinds + custom state.
public enum ExportPresetKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case originalHigh
    case socialDirect
    case quickShare
    case custom

    public static let builtInPresets: [ExportPresetKind] = [.originalHigh, .socialDirect, .quickShare]

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .originalHigh: "原图高画质"
        case .socialDirect: "社交直出"
        case .quickShare: "快速分享"
        case .custom: "自定义"
        }
    }

    public var videoShortTitle: String {
        switch self {
        case .originalHigh: "原片高画质"
        case .socialDirect: "社交直出"
        case .quickShare: "快速分享"
        case .custom: "自定义"
        }
    }

    public var subtitle: String {
        switch self {
        case .originalHigh: "HEIC 98% · 原图 P3 · 保留 EXIF"
        case .socialDirect: "小红书/IG · JPEG 92% · 2560px sRGB"
        case .quickShare: "微信 · JPEG 82% · 2048px · 去 EXIF"
        case .custom: "手动调整参数"
        }
    }
}

/// Unified persisted photo & video export configuration used by both `Export` tab and `Develop` sheets.
public struct ExportConfiguration: Codable, Equatable, Hashable, Sendable {
    public var photoFormat: PhotoExportFormat
    /// Compression quality in `0.60...1.00` (applies to JPEG & HEIC).
    public var photoQuality: Double
    public var photoDimensionLimit: PhotoExportDimensionLimit
    public var photoColorSpace: PhotoExportColorSpace
    public var preserveEXIF: Bool

    public var videoCodec: ExportVideoCodec
    public var videoResolution: ExportResolution
    public var videoQuality: ExportVideoQuality
    public var videoFrameRate: ExportVideoFrameRate
    public var videoIncludeAudio: Bool

    public var presetKind: ExportPresetKind

    private static let userDefaultsKey = "veyo.exportConfiguration.v1"

    public init(
        photoFormat: PhotoExportFormat = .heic,
        photoQuality: Double = 0.98,
        photoDimensionLimit: PhotoExportDimensionLimit = .original,
        photoColorSpace: PhotoExportColorSpace = .displayP3,
        preserveEXIF: Bool = true,
        videoCodec: ExportVideoCodec = .hevc8Bit,
        videoResolution: ExportResolution = .original,
        videoQuality: ExportVideoQuality = .high,
        videoFrameRate: ExportVideoFrameRate = .original,
        videoIncludeAudio: Bool = true,
        presetKind: ExportPresetKind = .originalHigh
    ) {
        self.photoFormat = photoFormat
        self.photoQuality = min(max(photoQuality, 0.60), 1.00)
        self.photoDimensionLimit = photoDimensionLimit
        self.photoColorSpace = photoColorSpace
        self.preserveEXIF = preserveEXIF
        self.videoCodec = videoCodec
        self.videoResolution = videoResolution
        self.videoQuality = videoQuality
        self.videoFrameRate = videoFrameRate
        self.videoIncludeAudio = videoIncludeAudio
        self.presetKind = presetKind
    }

    private enum CodingKeys: String, CodingKey {
        case photoFormat, photoQuality, photoDimensionLimit, photoColorSpace, preserveEXIF
        case videoCodec, videoResolution, videoQuality, videoFrameRate, videoIncludeAudio, presetKind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.photoFormat = try container.decodeIfPresent(PhotoExportFormat.self, forKey: .photoFormat) ?? .heic
        let rawQuality = try container.decodeIfPresent(Double.self, forKey: .photoQuality) ?? 0.98
        self.photoQuality = min(max(rawQuality, 0.60), 1.00)
        self.photoDimensionLimit = try container.decodeIfPresent(PhotoExportDimensionLimit.self, forKey: .photoDimensionLimit) ?? .original
        self.photoColorSpace = try container.decodeIfPresent(PhotoExportColorSpace.self, forKey: .photoColorSpace) ?? .displayP3
        self.preserveEXIF = try container.decodeIfPresent(Bool.self, forKey: .preserveEXIF) ?? true
        self.videoCodec = try container.decodeIfPresent(ExportVideoCodec.self, forKey: .videoCodec) ?? .hevc8Bit
        self.videoResolution = try container.decodeIfPresent(ExportResolution.self, forKey: .videoResolution) ?? .original
        self.videoQuality = try container.decodeIfPresent(ExportVideoQuality.self, forKey: .videoQuality) ?? .high
        self.videoFrameRate = try container.decodeIfPresent(ExportVideoFrameRate.self, forKey: .videoFrameRate) ?? .original
        self.videoIncludeAudio = try container.decodeIfPresent(Bool.self, forKey: .videoIncludeAudio) ?? true
        self.presetKind = try container.decodeIfPresent(ExportPresetKind.self, forKey: .presetKind) ?? .originalHigh
    }

    public static func preset(_ kind: ExportPresetKind) -> ExportConfiguration {
        switch kind {
        case .originalHigh:
            return ExportConfiguration(
                photoFormat: .heic,
                photoQuality: 0.98,
                photoDimensionLimit: .original,
                photoColorSpace: .displayP3,
                preserveEXIF: true,
                videoCodec: .hevc8Bit,
                videoResolution: .original,
                videoQuality: .high,
                videoFrameRate: .original,
                videoIncludeAudio: true,
                presetKind: .originalHigh
            )
        case .socialDirect:
            return ExportConfiguration(
                photoFormat: .jpeg,
                photoQuality: 0.92,
                photoDimensionLimit: .px2560,
                photoColorSpace: .sRGB,
                preserveEXIF: true,
                videoCodec: .h264,
                videoResolution: .uhd4K,
                videoQuality: .high,
                videoFrameRate: .original,
                videoIncludeAudio: true,
                presetKind: .socialDirect
            )
        case .quickShare:
            return ExportConfiguration(
                photoFormat: .jpeg,
                photoQuality: 0.82,
                photoDimensionLimit: .px2048,
                photoColorSpace: .sRGB,
                preserveEXIF: false,
                videoCodec: .h264,
                videoResolution: .hd1080p,
                videoQuality: .compact,
                videoFrameRate: .fps30,
                videoIncludeAudio: true,
                presetKind: .quickShare
            )
        case .custom:
            var cfg = preset(.originalHigh)
            cfg.presetKind = .custom
            return cfg
        }
    }

    public func matchesParameters(of other: ExportConfiguration) -> Bool {
        photoFormat == other.photoFormat &&
        abs(photoQuality - other.photoQuality) < 0.005 &&
        photoDimensionLimit == other.photoDimensionLimit &&
        photoColorSpace == other.photoColorSpace &&
        preserveEXIF == other.preserveEXIF &&
        videoCodec == other.videoCodec &&
        videoResolution == other.videoResolution &&
        videoQuality == other.videoQuality &&
        videoFrameRate == other.videoFrameRate &&
        videoIncludeAudio == other.videoIncludeAudio
    }

    public func matchedBuiltInPresetKind() -> ExportPresetKind {
        for kind in ExportPresetKind.builtInPresets {
            if matchesParameters(of: Self.preset(kind)) {
                return kind
            }
        }
        return .custom
    }

    public var videoExportPreset: ExportPreset {
        ExportPreset(
            codec: videoCodec,
            resolution: videoResolution,
            quality: videoQuality,
            frameRate: videoFrameRate,
            includeAudio: videoIncludeAudio
        )
    }

    public var photoQualityPercent: Int {
        Int((photoQuality * 100.0).rounded())
    }

    public var photoSummaryText: String {
        let formatPart = photoFormat.supportsCompressionQuality
            ? "\(photoFormat.shortTitle) \(photoQualityPercent)%"
            : photoFormat.shortTitle
        let exifPart = preserveEXIF ? "保留 EXIF" : "去 EXIF"
        return "\(formatPart) · \(photoDimensionLimit.shortLabel) · \(photoColorSpace.displayName) · \(exifPart)"
    }

    public var videoSummaryText: String {
        let audioPart = videoIncludeAudio ? "保留音频" : "静音"
        return "\(videoCodec.shortName) · \(videoResolution.shortName) · \(videoQuality.displayName) · \(videoFrameRate.shortName) · \(audioPart)"
    }

    public func estimatedVideoSizeText(
        durationSeconds: Double,
        sourceWidth: Int,
        sourceHeight: Int,
        sourceFPS: Double
    ) -> String {
        let safeDuration = max(0.5, durationSeconds)
        let dims = videoResolution.resolvedDimensions(sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        let safeFPS = (sourceFPS > 0 && sourceFPS.isFinite) ? sourceFPS : 30.0
        let effectiveFPS = videoFrameRate.targetFPS.map { min(safeFPS, $0) } ?? safeFPS
        let videoBitrate = Double(videoQuality.targetBitrate(
            width: dims.width,
            height: dims.height,
            fps: effectiveFPS,
            codec: videoCodec
        ))
        let audioBitrate = videoIncludeAudio ? 256_000.0 : 0.0
        let estimatedBytes = safeDuration * (videoBitrate + audioBitrate) / 8.0
        let mb = estimatedBytes / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "预计约 %.2f GB · Rec.709 MP4", mb / 1024.0)
        } else if mb >= 10.0 {
            return String(format: "预计约 %.0f MB · Rec.709 MP4", mb)
        } else {
            return String(format: "预计约 %.1f MB · Rec.709 MP4", max(0.1, mb))
        }
    }

    public func summaryText(includesPhotos: Bool, includesVideos: Bool) -> String {
        switch (includesPhotos, includesVideos) {
        case (true, true):
            return "照片 \(photoSummaryText)  |  影片 \(videoSummaryText)"
        case (true, false):
            return photoSummaryText
        case (false, true):
            return videoSummaryText
        case (false, false):
            return photoSummaryText
        }
    }

    public static func loadSaved() -> ExportConfiguration {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
              let decoded = try? JSONDecoder().decode(ExportConfiguration.self, from: data) else {
            return .preset(.originalHigh)
        }
        return decoded
    }

    public func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.userDefaultsKey)
    }
}

/// Live progress snapshot emitted during hardware video export.
public struct ExportProgress: Sendable, Equatable {
    public let fraction: Double
    public let framesCompleted: Int
    public let estimatedFrames: Int
    public let elapsedSeconds: Double

    public init(
        fraction: Double,
        framesCompleted: Int,
        estimatedFrames: Int,
        elapsedSeconds: Double
    ) {
        self.fraction = min(max(fraction, 0), 1)
        self.framesCompleted = framesCompleted
        self.estimatedFrames = max(1, estimatedFrames)
        self.elapsedSeconds = max(0, elapsedSeconds)
    }
}
