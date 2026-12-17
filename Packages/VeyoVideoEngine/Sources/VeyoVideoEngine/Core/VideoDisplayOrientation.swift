import CoreGraphics
import Foundation
import simd

/// Upright display orientation derived from an `AVAssetTrack.preferredTransform`.
public struct VideoDisplayOrientation: Equatable, Sendable {
    /// Clockwise 90-degree turns needed to display the decoded buffer upright (0, 1, 2, or 3).
    public let quarterTurns: Int
    public let isMirrored: Bool

    public static let upright = VideoDisplayOrientation(quarterTurns: 0, isMirrored: false)

    public init(quarterTurns: Int = 0, isMirrored: Bool = false) {
        let normalized = ((quarterTurns % 4) + 4) % 4
        self.quarterTurns = normalized
        self.isMirrored = isMirrored
    }

    public init(preferredTransform t: CGAffineTransform) {
        let det = t.a * t.d - t.b * t.c
        let mirrored = det < 0
        let angle = atan2(Double(t.b), Double(t.a))
        let rawTurns = Int((angle / (.pi / 2.0)).rounded())
        let turns = ((rawTurns % 4) + 4) % 4
        self.init(quarterTurns: turns, isMirrored: mirrored)
    }

    public func displayDimensions(forWidth width: Int, height: Int) -> (width: Int, height: Int) {
        if quarterTurns % 2 == 1 {
            return (max(1, height), max(1, width))
        }
        return (max(1, width), max(1, height))
    }

    /// Computes normalized device coordinate scale/offset to aspect-fit content inside a viewport.
    public static func aspectFitNDCTransform(
        viewportSize: CGSize,
        contentAspect: CGFloat
    ) -> (scaleX: Float, scaleY: Float, offsetX: Float, offsetY: Float) {
        let safeW = max(1.0, viewportSize.width)
        let safeH = max(1.0, viewportSize.height)
        let viewAspect = safeW / safeH
        let safeContentAspect = (contentAspect.isFinite && contentAspect > 0.01) ? contentAspect : (16.0 / 9.0)

        let scaleX: CGFloat
        let scaleY: CGFloat
        if safeContentAspect >= viewAspect {
            scaleX = 1.0
            scaleY = viewAspect / safeContentAspect
        } else {
            scaleX = safeContentAspect / viewAspect
            scaleY = 1.0
        }
        return (Float(scaleX), Float(scaleY), 0.0, 0.0)
    }
}
