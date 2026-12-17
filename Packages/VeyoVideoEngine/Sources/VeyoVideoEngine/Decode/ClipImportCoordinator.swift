import Foundation
import VeyoMobileCore

/// Result of importing either a VideoToolbox-decodable clip or a `.CRM` container.
public enum ClipImportResult {
    case playableVideo(
        decoder: AVFoundationFrameDecoder,
        initialFrame: DecodedVideoFrame?,
        suggestedProfile: ColorInputProfile
    )
    case crmContainer(
        metadata: VideoClipMetadata,
        containerInfo: CRMContainerInfo,
        companionProxyURL: URL?,
        isNativeBackendAvailable: Bool
    )
}

/// Unified import router dispatching `.crm` vs standard `.mp4`/`.mov` streams.
public enum ClipImportCoordinator {
    @MainActor
    public static func open(
        url: URL,
        crmBackend: any CRMDecoderBackend = CRMDecoderRegistry.defaultBackend
    ) async throws -> ClipImportResult {
        if url.pathExtension.lowercased() == "crm" {
            let info = try CRMContainerParser.parse(url: url)
            let metadata = info.toClipMetadata(filename: url.lastPathComponent)
            let proxyURL = CRMProxyResolver.findCompanionProxy(for: url)
            return .crmContainer(
                metadata: metadata,
                containerInfo: info,
                companionProxyURL: proxyURL,
                isNativeBackendAvailable: crmBackend.isAvailable
            )
        }

        let opened = try await AVFoundationFrameDecoder.open(url: url)
        return .playableVideo(
            decoder: opened.decoder,
            initialFrame: opened.initialFrame,
            suggestedProfile: opened.decoder.metadata.logProfileHint.suggestedInputProfile
        )
    }
}
