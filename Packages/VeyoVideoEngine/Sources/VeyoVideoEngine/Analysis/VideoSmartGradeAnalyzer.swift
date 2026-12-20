@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import VeyoMobileCore
import Vision
import simd

/// On-device video keyframe analyzer for Smart Auto-Grade (macOS parity).
/// Samples 3 keyframes across the clip's active trim range, applies CST decoding when
/// the clip is Log-encoded, computes luma/color telemetry, and runs lightweight Vision
/// face + scene classification on the middle keyframe.
public enum VideoSmartGradeAnalyzer {
    private static let sampleFractions: [Double] = [0.18, 0.50, 0.82]
    private static let sampleWidth = 128
    private static let sampleHeight = 72

    public static func analyzeClip(
        clipID: UUID,
        asset: AVAsset,
        trimStartSeconds: Double = 0,
        trimEndSeconds: Double? = nil,
        baseGrade: MobileGradeConfiguration
    ) async -> VideoSmartGradeAnalysis {
        let rawDuration = (try? await asset.load(.duration).seconds) ?? 0
        let totalDuration = rawDuration.isFinite && rawDuration > 0 ? rawDuration : 1.0
        let startSec = max(0, min(trimStartSeconds, max(0, totalDuration - 0.1)))
        let endSec: Double
        if let trimEndSeconds, trimEndSeconds > startSec + 0.1 {
            endSec = min(trimEndSeconds, totalDuration)
        } else {
            endSec = totalDuration
        }
        let span = max(0.05, endSec - startSec)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 512, height: 512)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let cstGrade: MobileGradeConfiguration? = baseGrade.inputProfile.isLog
            ? MobileGradeConfiguration(
                inputProfile: baseGrade.inputProfile,
                toneMapping: baseGrade.toneMapping
            )
            : nil
        let quantization = ColorScience.YCbCrQuantization.make(
            bitDepth: 10,
            storageBitDepth: 10,
            fullRange: false
        )

        var frameMetrics: [VideoFrameColorMetrics] = []
        frameMetrics.reserveCapacity(sampleFractions.count)

        for (index, frac) in sampleFractions.enumerated() {
            if Task.isCancelled { break }
            let targetSec = min(max(0, startSec + span * frac), max(0, totalDuration - 0.02))
            let cmTime = CMTime(seconds: targetSec, preferredTimescale: 600)

            guard let cgImage = try? await generator.image(at: cmTime).image else {
                continue
            }

            // Run lightweight Vision face + scene classification on the middle frame only
            var faceCount = 0
            var sceneLabels: [String] = []
            if index == 1 {
                let visionResult = classifyFrameWithVision(cgImage)
                faceCount = visionResult.faceCount
                sceneLabels = visionResult.labels
            }

            if let metrics = extractColorMetrics(
                from: cgImage,
                timestampSeconds: targetSec,
                cstGrade: cstGrade,
                quantization: quantization,
                faceCount: faceCount,
                sceneLabels: sceneLabels
            ) {
                frameMetrics.append(metrics)
            }
        }

        return VideoSmartGradePredictor.predict(
            clipID: clipID,
            baseGrade: baseGrade,
            frameMetrics: frameMetrics
        )
    }

    private static func extractColorMetrics(
        from cgImage: CGImage,
        timestampSeconds: Double,
        cstGrade: MobileGradeConfiguration?,
        quantization: ColorScience.YCbCrQuantization,
        faceCount: Int,
        sceneLabels: [String]
    ) -> VideoFrameColorMetrics? {
        let width = sampleWidth
        let height = sampleHeight
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let drew = rgba.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let ptr = rawBuffer.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }

        let totalPixels = width * height
        var lumas = [Double]()
        lumas.reserveCapacity(totalPixels)

        let lumaWeights = ColorScience.rec709Luma.weights
        var highlightClipCount = 0
        var shadowCrushCount = 0

        var shadowR = 0.0, shadowG = 0.0, shadowB = 0.0
        var shadowCount = 0
        var midR = 0.0, midG = 0.0, midB = 0.0
        var midCount = 0

        var satSum = 0.0
        var vividGreenCount = 0
        var skinCount = 0

        for idx in stride(from: 0, to: rgba.count, by: 4) {
            var rgb = SIMD3<Double>(
                Double(rgba[idx]) / 255.0,
                Double(rgba[idx + 1]) / 255.0,
                Double(rgba[idx + 2]) / 255.0
            )

            if let cstGrade {
                rgb = ColorScience.evaluateGrade(
                    rgbPrime: rgb,
                    quantization: quantization,
                    grade: cstGrade
                )
            }

            let r = min(max(rgb.x, 0.0), 1.0)
            let g = min(max(rgb.y, 0.0), 1.0)
            let b = min(max(rgb.z, 0.0), 1.0)
            let luma = r * lumaWeights.x + g * lumaWeights.y + b * lumaWeights.z
            lumas.append(luma)

            if luma > 0.96 { highlightClipCount += 1 }
            if luma < 0.04 { shadowCrushCount += 1 }

            if luma >= 0.05 && luma < 0.25 {
                shadowR += r
                shadowG += g
                shadowB += b
                shadowCount += 1
            } else if luma >= 0.25 && luma <= 0.75 {
                midR += r
                midG += g
                midB += b
                midCount += 1
            }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 1e-4 ? (delta / maxC) : 0.0
            satSum += sat

            if delta > 0.06 && g > r * 1.08 && g > b * 1.10 && sat > 0.22 {
                vividGreenCount += 1
            }

            // Simple Rec.709 skin-tone heuristic
            if r > 0.30 && g > 0.16 && b > 0.09 &&
                r > g && g > b &&
                (r - g) > 0.05 && (r - b) > 0.10 &&
                sat > 0.14 && sat < 0.65 &&
                luma > 0.20 && luma < 0.85 {
                skinCount += 1
            }
        }

        lumas.sort()
        func percentile(_ p: Double) -> Double {
            guard !lumas.isEmpty else { return 0 }
            let idx = min(max(Int((Double(lumas.count - 1) * p).rounded()), 0), lumas.count - 1)
            return lumas[idx]
        }

        let denom = Double(max(1, totalPixels))
        let meanShadowRGB: [Double] = shadowCount > 0
            ? [shadowR / Double(shadowCount), shadowG / Double(shadowCount), shadowB / Double(shadowCount)]
            : [0.15, 0.15, 0.15]
        let meanMidtoneRGB: [Double] = midCount > 0
            ? [midR / Double(midCount), midG / Double(midCount), midB / Double(midCount)]
            : [0.45, 0.45, 0.45]

        return VideoFrameColorMetrics(
            timestampSeconds: timestampSeconds,
            lumaP02: percentile(0.02),
            lumaP05: percentile(0.05),
            lumaP50: percentile(0.50),
            lumaP95: percentile(0.95),
            lumaP98: percentile(0.98),
            highlightClipRatio: Double(highlightClipCount) / denom,
            shadowCrushRatio: Double(shadowCrushCount) / denom,
            meanShadowRGB: meanShadowRGB,
            meanMidtoneRGB: meanMidtoneRGB,
            meanSaturation: satSum / denom,
            vividGreenRatio: Double(vividGreenCount) / denom,
            skinPixelRatio: Double(skinCount) / denom,
            faceCount: faceCount,
            sceneLabels: sceneLabels
        )
    }

    private static func classifyFrameWithVision(_ cgImage: CGImage) -> (faceCount: Int, labels: [String]) {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let faceRequest = VNDetectFaceRectanglesRequest()
        let classifyRequest = VNClassifyImageRequest()
        do {
            try handler.perform([faceRequest, classifyRequest])
        } catch {
            return (0, [])
        }
        let faces = faceRequest.results?.count ?? 0
        let labels = (classifyRequest.results ?? [])
            .filter { $0.confidence >= 0.25 }
            .prefix(8)
            .map(\.identifier)
        return (faces, Array(labels))
    }
}
