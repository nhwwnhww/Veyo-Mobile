import Foundation

/// Output video codec for mobile Rec.709 MP4 export.
public enum ExportVideoCodec: String, CaseIterable, Identifiable, Codable, Sendable {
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
public enum ExportResolution: String, CaseIterable, Identifiable, Codable, Sendable {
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

/// Configuration for a single-clip mobile MP4 export job.
public struct ExportPreset: Codable, Equatable, Sendable {
    public var codec: ExportVideoCodec
    public var resolution: ExportResolution

    public static let `default` = ExportPreset()

    public init(
        codec: ExportVideoCodec = .hevc8Bit,
        resolution: ExportResolution = .original
    ) {
        self.codec = codec
        self.resolution = resolution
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
