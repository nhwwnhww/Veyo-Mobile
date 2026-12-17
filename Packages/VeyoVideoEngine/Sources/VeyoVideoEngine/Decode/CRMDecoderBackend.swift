import CCRMBridge
import CoreMedia
import Foundation
import VeyoMobileCore

/// Abstraction for native C/C++ or companion-service Canon Cinema RAW Light (`.CRM`) decoders.
public protocol CRMDecoderBackend: Sendable {
    var backendName: String { get }
    var isAvailable: Bool { get }
    @MainActor
    func createFrameDecoder(
        url: URL,
        containerInfo: CRMContainerInfo
    ) async throws -> VideoFrameDecoder
}

/// Default bridge querying the `CCRMBridge` C ABI stub.
public struct CCRMBridgeBackend: CRMDecoderBackend {
    public let backendName = "Canon Cinema RAW Light Native Bridge"

    public init() {}

    public var isAvailable: Bool {
        veyo_crm_backend_is_available()
    }

    @MainActor
    public func createFrameDecoder(
        url: URL,
        containerInfo: CRMContainerInfo
    ) async throws -> VideoFrameDecoder {
        guard isAvailable else {
            throw VideoEngineError.crmDecoderUnavailable(
                "当前 iOS 端尚未集成原生 .CRM 解码 SDK；请加载同目录伴随代理 MP4 进行实时调色。"
            )
        }
        return CRMPlaceholderFrameDecoder(
            metadata: containerInfo.toClipMetadata(filename: url.lastPathComponent)
        )
    }
}

public enum CRMDecoderRegistry {
    public static let defaultBackend: any CRMDecoderBackend = CCRMBridgeBackend()
}

/// Honest placeholder decoder returned when `.CRM` metadata is parsed without an active native pixel backend.
@MainActor
public final class CRMPlaceholderFrameDecoder: VideoFrameDecoder {
    public let metadata: VideoClipMetadata
    public let orientation: VideoDisplayOrientation = .upright
    public var durationSeconds: Double { metadata.durationSeconds }
    public var currentTimeSeconds: Double { 0 }
    public var isPlaying: Bool { false }
    public var canPlayFrames: Bool { false }
    public var onPlaybackDidEnd: (@MainActor () -> Void)?
    public var onMediaUnavailable: (@MainActor (_ reason: String) -> Void)?

    public init(metadata: VideoClipMetadata) {
        self.metadata = metadata
    }

    public func isSourceReachable() -> Bool { true }
    public func play() {}
    public func pause() {}
    public func seek(to seconds: Double, accurate: Bool) async {}
    public func pullFrameForDisplay(hostTime: CFTimeInterval) -> DecodedVideoFrame? { nil }
    public func pullFrameAtCurrentTime() -> DecodedVideoFrame? { nil }
    public func close() {}
}
