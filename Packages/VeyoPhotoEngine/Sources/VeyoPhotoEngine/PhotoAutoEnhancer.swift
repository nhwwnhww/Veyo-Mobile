import CoreGraphics
import CoreImage
import Foundation
import VeyoMobileCore

/// Standalone 8-bit sRGB histogram-based Smart Auto-Enhance analyzer for RAW and still photos.
/// Evaluates luminance strictly in gamma-encoded 8-bit sRGB (`0.0...1.0`) with highlight protection
/// so linear working-space RAW proxies are never misread as underexposed.
public struct PhotoAutoEnhancer: Sendable {
    public init() {}

    /// Analyzes the 8-bit sRGB luminance distribution of `ciImage` and computes a restrained,
    /// highlight-protected starter `Basic` recipe (Lightroom / Apple Photos style).
    public func computeRecipe(from ciImage: CIImage, ciContext: CIContext) -> PhotoPresetRecipe {
        let extent = ciImage.extent
        guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
            return .identity
        }

        // Normalize origin to (0, 0) and downscale to <=160px long edge for fast sampling.
        let originNormalized = (abs(extent.origin.x) > 0.001 || abs(extent.origin.y) > 0.001)
            ? ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            : ciImage
        let longEdge = max(originNormalized.extent.width, originNormalized.extent.height)
        let sampleImage: CIImage
        if longEdge > 160 {
            let scale = 160.0 / longEdge
            sampleImage = originNormalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            sampleImage = originNormalized
        }

        let width = max(1, Int(sampleImage.extent.width.rounded(.down)))
        let height = max(1, Int(sampleImage.extent.height.rounded(.down)))
        guard width >= 2, height >= 2 else {
            return .identity
        }

        let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        ciContext.render(
            sampleImage,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: srgbColorSpace
        )

        var histogram = [Int](repeating: 0, count: 256)
        let pixelCount = width * height
        var overexposedCount = 0

        for idx in 0..<pixelCount {
            let base = idx * 4
            let r = Double(pixels[base])
            let g = Double(pixels[base + 1])
            let b = Double(pixels[base + 2])
            let luma = min(255, max(0, Int((0.2126 * r + 0.7152 * g + 0.0722 * b).rounded())))
            histogram[luma] += 1
            if luma > 240 { // > 0.94 in 0.0...1.0 sRGB
                overexposedCount += 1
            }
        }

        func quantile(_ target: Double) -> Double {
            let targetCount = max(1, Int((Double(pixelCount) * target).rounded(.up)))
            var acc = 0
            for bin in 0..<256 {
                acc += histogram[bin]
                if acc >= targetCount {
                    return Double(bin) / 255.0
                }
            }
            return 1.0
        }

        let p05 = quantile(0.05)
        let p50 = quantile(0.50)
        let p95 = quantile(0.95)
        let overexposedRatio = Double(overexposedCount) / Double(pixelCount)
        let spread = max(0.05, p95 - p05)

        // 1. Exposure: target median p50 in 0.42...0.47, clamped to -0.45...+0.50 EV, with strict highlight guard.
        var exposure: Double
        if p50 < 0.42 {
            exposure = min(0.50, (0.44 - p50) * 1.45)
        } else if p50 > 0.47 {
            exposure = max(-0.45, (0.46 - p50) * 1.35)
        } else {
            exposure = 0.0
        }

        if p95 > 0.84 || overexposedRatio > 0.02 {
            exposure = min(exposure, 0.10)
        }
        if p95 > 0.92 || overexposedRatio > 0.06 {
            exposure = min(exposure, 0.0)
        }
        exposure = min(max(exposure, -0.45), 0.50)
        exposure = (exposure * 20.0).rounded() / 20.0

        // 2. Highlights: gentle recovery (-10...-45) when p95 > 0.80 or highlights approach clipping.
        var highlights = 0.0
        if p95 > 0.80 || overexposedRatio > 0.015 {
            let raw = max(0.0, p95 - 0.80) * 180.0 + max(0.0, overexposedRatio - 0.015) * 260.0
            highlights = -min(45.0, max(10.0, raw.rounded()))
        }

        // 3. Shadows: lift (+8...+30) ONLY when genuinely underexposed/backlit (p05 < 0.05 && p50 < 0.36).
        // Normal daytime photos (p05 >= 0.08) keep shadows untouched for crisp depth.
        var shadows = 0.0
        if p05 < 0.05 && p50 < 0.36 {
            let raw = (0.36 - p50) * 85.0 + (0.05 - p05) * 180.0
            shadows = min(30.0, max(8.0, raw.rounded()))
        }

        // 4. Contrast: restrained 3D micro-contrast (+6...+16) without blowing highlights.
        let contrast: Double
        if spread < 0.65 {
            contrast = min(16.0, max(10.0, ((0.85 - spread) * 32.0).rounded()))
        } else if spread < 0.82 {
            contrast = min(12.0, max(6.0, ((0.92 - spread) * 35.0).rounded()))
        } else {
            contrast = 6.0
        }

        // 5. Saturation: subtle natural clarity (+4...+12).
        let saturation: Double = spread < 0.65 ? 10.0 : (p50 < 0.38 ? 8.0 : 6.0)

        return PhotoPresetRecipe(
            exposure: exposure,
            contrast: contrast,
            highlights: highlights,
            shadows: shadows,
            temperature: 0.0,
            saturation: saturation
        )
    }
}
