import CoreMedia
import CoreVideo
import Foundation
import VeyoMobileCore

/// Decoded video frame ready for zero-copy Metal upload.
public struct DecodedVideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let presentationTime: CMTime

    public init(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        self.pixelBuffer = pixelBuffer
        self.presentationTime = presentationTime
    }
}

/// Unified decoding protocol decoupling `AVFoundation` hardware playback from `.CRM` backends.
@MainActor
public protocol VideoFrameDecoder: AnyObject {
    var metadata: VideoClipMetadata { get }
    var orientation: VideoDisplayOrientation { get }
    var durationSeconds: Double { get }
    var currentTimeSeconds: Double { get }
    var isPlaying: Bool { get }
    var canPlayFrames: Bool { get }
    var onPlaybackDidEnd: (@MainActor () -> Void)? { get set }
    var onMediaUnavailable: (@MainActor (_ reason: String) -> Void)? { get set }

    func isSourceReachable() -> Bool
    func play()
    func pause()
    func seek(to seconds: Double, accurate: Bool) async
    func pullFrameForDisplay(hostTime: CFTimeInterval) -> DecodedVideoFrame?
    func pullFrameAtCurrentTime() -> DecodedVideoFrame?
    func close()
}
