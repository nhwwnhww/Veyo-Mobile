import Foundation

/// Container type for imported media assets.
public enum MediaContainerKind: String, Codable, Equatable, Sendable {
    case standardVideo
    case canonCRM
}

/// Chroma subsampling layout reported by container or bitstream headers.
public enum ChromaSubsampling: String, Codable, Equatable, Sendable {
    case yuv420
    case yuv422
    case yuv444
    case rawBayer

    public var displayName: String {
        switch self {
        case .yuv420: "4:2:0"
        case .yuv422: "4:2:2"
        case .yuv444: "4:4:4"
        case .rawBayer: "RAW Bayer"
        }
    }
}

/// Heuristic Log / RAW color profile detected from clip metadata and container tags.
public enum LogProfileHint: String, Codable, Equatable, Sendable {
    case none
    case canonLog3Probable
    case canonLog2Probable
    case canonRAWLog
    case appleLogProbable
    case djiDLogMProbable
    case djiHLGProbable

    public var suggestedInputProfile: ColorInputProfile {
        switch self {
        case .none: .off
        case .canonLog3Probable, .canonRAWLog: .canonLog3ToRec709
        case .canonLog2Probable: .canonLog2ToRec709
        case .appleLogProbable: .appleLogToRec709
        case .djiDLogMProbable: .djiDLogMToRec709
        case .djiHLGProbable: .djiHLGToRec709
        }
    }

    public var badgeLabel: String? {
        switch self {
        case .none: nil
        case .canonLog3Probable: "C-Log3"
        case .canonLog2Probable: "C-Log2"
        case .canonRAWLog: "Cinema RAW"
        case .appleLogProbable: "Apple Log"
        case .djiDLogMProbable: "D-Log M"
        case .djiHLGProbable: "HLG"
        }
    }
}

/// Technical specifications extracted from an imported video or `.CRM` clip.
public struct VideoClipMetadata: Codable, Equatable, Sendable {
    public let filename: String
    public let fileSizeBytes: Int64?
    public let containerKind: MediaContainerKind
    public let durationSeconds: Double
    public let nominalFrameRate: Double
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let codecFourCC: String
    public let codecDisplayName: String
    public let bitDepth: Int?
    public let chromaSubsampling: ChromaSubsampling?
    public let isFullRange: Bool?
    public let colorPrimaries: String?
    public let transferFunction: String?
    public let ycbcrMatrix: String?
    public let cameraMake: String?
    public let cameraModel: String?
    public let compressorVersion: String?
    public let hasAudio: Bool
    public let logProfileHint: LogProfileHint

    public init(
        filename: String,
        fileSizeBytes: Int64? = nil,
        containerKind: MediaContainerKind = .standardVideo,
        durationSeconds: Double,
        nominalFrameRate: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        codecFourCC: String,
        codecDisplayName: String,
        bitDepth: Int? = nil,
        chromaSubsampling: ChromaSubsampling? = nil,
        isFullRange: Bool? = nil,
        colorPrimaries: String? = nil,
        transferFunction: String? = nil,
        ycbcrMatrix: String? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        compressorVersion: String? = nil,
        hasAudio: Bool = false,
        logProfileHint: LogProfileHint = .none
    ) {
        self.filename = filename
        self.fileSizeBytes = fileSizeBytes
        self.containerKind = containerKind
        self.durationSeconds = durationSeconds
        self.nominalFrameRate = nominalFrameRate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.codecFourCC = codecFourCC
        self.codecDisplayName = codecDisplayName
        self.bitDepth = bitDepth
        self.chromaSubsampling = chromaSubsampling
        self.isFullRange = isFullRange
        self.colorPrimaries = colorPrimaries
        self.transferFunction = transferFunction
        self.ycbcrMatrix = ycbcrMatrix
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.compressorVersion = compressorVersion
        self.hasAudio = hasAudio
        self.logProfileHint = logProfileHint
    }

    /// Compact resolution tier label such as `"6K"`, `"4K"`, or `"1080p"`.
    public var resolutionTierLabel: String {
        let longEdge = max(pixelWidth, pixelHeight)
        if longEdge >= 5760 { return "6K" }
        if longEdge >= 3840 { return "4K" }
        if longEdge >= 2560 { return "2.7K" }
        if longEdge >= 1920 { return "1080p" }
        if longEdge >= 1280 { return "720p" }
        if pixelWidth > 0 && pixelHeight > 0 {
            return "\(pixelWidth)×\(pixelHeight)"
        }
        return "未知分辨率"
    }

    /// Compact technical badge suitable for the iPhone top bar (e.g. `"4K 10-bit 4:2:2"` or `"6K 12-bit .CRM"`).
    public var compactBadgeText: String {
        var parts: [String] = [resolutionTierLabel]
        if let bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        if containerKind == .canonCRM {
            parts.append(".CRM")
        } else if let chromaSubsampling {
            parts.append(chromaSubsampling.displayName)
        }
        if let logLabel = logProfileHint.badgeLabel, containerKind != .canonCRM {
            parts.append(logLabel)
        }
        return parts.joined(separator: " ")
    }

    public var formattedFileSize: String? {
        guard let fileSizeBytes, fileSizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    public static func formatTimecode(seconds: Double, fps: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00:00:00" }
        let safeFPS = max(1.0, fps.isFinite && fps > 0 ? fps.rounded() : 24.0)
        let totalFrames = Int((seconds * safeFPS).rounded(.down))
        let fpsInt = Int(safeFPS)
        let frames = totalFrames % fpsInt
        let totalSeconds = totalFrames / fpsInt
        let secs = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, secs, frames)
    }
}
