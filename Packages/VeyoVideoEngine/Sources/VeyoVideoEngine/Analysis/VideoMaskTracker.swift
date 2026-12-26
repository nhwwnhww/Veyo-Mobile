import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import VeyoMobileCore
import Vision

/// 锚点帧视频蒙版生成结果
public struct VideoMaskGenerationResult: @unchecked Sendable {
    public let maskImage: CGImage
    public let bounds: VideoMaskNormalizedRect
    public let confidence: Double
    public let summary: String

    public init(
        maskImage: CGImage,
        bounds: VideoMaskNormalizedRect,
        confidence: Double,
        summary: String
    ) {
        self.maskImage = maskImage
        self.bounds = bounds
        self.confidence = confidence
        self.summary = summary
    }
}

/// 轻量关键帧追踪进度
public struct VideoMaskTrackingProgress: Sendable {
    public let completedSamples: Int
    public let totalSamples: Int

    public var fraction: Double {
        guard totalSamples > 0 else { return 0 }
        return min(max(Double(completedSamples) / Double(totalSamples), 0.0), 1.0)
    }

    public init(completedSamples: Int, totalSamples: Int) {
        self.completedSamples = completedSamples
        self.totalSamples = totalSamples
    }
}

/// 性能优先的视频蒙版生成与轻量关键帧追踪引擎
/// 策略：锚点帧语义分割/框选/魔术笔生成轻量 R8 Alpha 纹理 + 稀疏关键帧 `VNTrackObjectRequest` 追踪 + Metal 60fps 实时仿射插值。
public enum VideoMaskTracker {

    private static let maskCanvasSize = 256

    // MARK: - 锚点帧蒙版生成

    public static func generateAnchorMask(
        from frameImage: CGImage,
        kind: VideoMaskKind,
        seedBox: VideoMaskNormalizedRect? = nil,
        brushPoints: [VideoMaskBrushPoint] = []
    ) -> VideoMaskGenerationResult {
        switch kind {
        case .person:
            if let result = generatePersonMask(from: frameImage) {
                return result
            }
            return generateSoftBoxMask(
                bounds: seedBox ?? VideoMaskNormalizedRect(x: 0.25, y: 0.14, width: 0.50, height: 0.78),
                summary: "未检测到清晰人物轮廓，已回退为中心人像区域"
            )

        case .subject, .object:
            if let result = generateForegroundSubjectMask(from: frameImage, seedBox: seedBox, kind: kind) {
                return result
            }
            return generateSoftBoxMask(
                bounds: seedBox ?? .defaultCenter,
                summary: "未检测到高置信度独立主体，已回退为柔边主体选区"
            )

        case .sky:
            return generateSemanticSceneMask(from: frameImage, scene: .sky)

        case .water:
            return generateSemanticSceneMask(from: frameImage, scene: .water)

        case .mountain:
            return generateSemanticSceneMask(from: frameImage, scene: .mountain)

        case .box:
            return generateSoftBoxMask(
                bounds: seedBox ?? .defaultCenter,
                summary: "已创建快速框选柔边蒙版"
            )

        case .brush:
            if !brushPoints.isEmpty {
                return generateBrushMask(points: brushPoints)
            }
            return generateSoftBoxMask(
                bounds: seedBox ?? .defaultCenter,
                summary: "已创建魔术笔默认选区"
            )
        }
    }

    // MARK: - 轻量稀疏关键帧追踪

    /// 在 `[trimStart, trimEnd]` 区间内以稀疏步长采样（性能优先，默认最多 28 个关键帧），
    /// 从锚点帧向后与向前分别运行 `VNTrackObjectRequest(.fast)`，输出供 Metal GPU 60fps 实时仿射插值的关键帧轨迹。
    public static func trackLightweightKeyframes(
        assetURL: URL,
        anchorTimeSeconds: Double,
        anchorBounds: VideoMaskNormalizedRect,
        trimStart: Double,
        trimEnd: Double,
        maxKeyframes: Int = 28,
        onProgress: (@Sendable (VideoMaskTrackingProgress) -> Void)? = nil
    ) async -> [VideoMaskTransformKeyframe] {
        let clampedStart = max(0.0, trimStart)
        let clampedEnd = max(clampedStart + 0.1, trimEnd)
        let anchorTime = min(max(anchorTimeSeconds, clampedStart), clampedEnd)
        let totalDuration = max(0.1, clampedEnd - clampedStart)

        let anchorKeyframe = VideoMaskTransformKeyframe(
            timeSeconds: anchorTime,
            centerX: anchorBounds.centerX,
            centerY: anchorBounds.centerY,
            width: anchorBounds.width,
            height: anchorBounds.height,
            confidence: 1.0
        )

        let budget = max(6, min(maxKeyframes, 36))
        let stride = max(0.35, totalDuration / Double(budget))

        var forwardTimes: [Double] = []
        var t = anchorTime + stride
        while t < clampedEnd - 0.05 {
            forwardTimes.append(t)
            t += stride
        }
        if clampedEnd - anchorTime > 0.15 {
            forwardTimes.append(clampedEnd)
        }

        var backwardTimes: [Double] = []
        t = anchorTime - stride
        while t > clampedStart + 0.05 {
            backwardTimes.append(t)
            t -= stride
        }
        if anchorTime - clampedStart > 0.15 {
            backwardTimes.append(clampedStart)
        }

        let totalSamples = forwardTimes.count + backwardTimes.count
        guard totalSamples > 0 else {
            onProgress?(VideoMaskTrackingProgress(completedSamples: 1, totalSamples: 1))
            return [anchorKeyframe]
        }

        let asset = AVURLAsset(url: assetURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

        var keyframes: [VideoMaskTransformKeyframe] = [anchorKeyframe]
        var completed = 0

        // 1. 向后追踪（anchor -> trimEnd）
        let forwardTracked = trackSequence(
            generator: generator,
            times: forwardTimes,
            initialBounds: anchorBounds,
            completedOffset: &completed,
            totalSamples: totalSamples,
            onProgress: onProgress
        )
        keyframes.append(contentsOf: forwardTracked)

        // 2. 向前追踪（anchor -> trimStart）
        if !Task.isCancelled {
            let backwardTracked = trackSequence(
                generator: generator,
                times: backwardTimes,
                initialBounds: anchorBounds,
                completedOffset: &completed,
                totalSamples: totalSamples,
                onProgress: onProgress
            )
            keyframes.append(contentsOf: backwardTracked)
        }

        return keyframes.sorted { $0.timeSeconds < $1.timeSeconds }
    }

    private static func trackSequence(
        generator: AVAssetImageGenerator,
        times: [Double],
        initialBounds: VideoMaskNormalizedRect,
        completedOffset: inout Int,
        totalSamples: Int,
        onProgress: (@Sendable (VideoMaskTrackingProgress) -> Void)?
    ) -> [VideoMaskTransformKeyframe] {
        guard !times.isEmpty else { return [] }

        let sequenceHandler = VNSequenceRequestHandler()
        var currentVisionBox = toVisionRect(initialBounds)
        var lastValidBounds = initialBounds
        var results: [VideoMaskTransformKeyframe] = []

        for sampleTime in times {
            if Task.isCancelled { break }
            let cmTime = CMTime(seconds: sampleTime, preferredTimescale: 600)
            guard let cgImage = try? generator.copyCGImage(at: cmTime, actualTime: nil) else {
                completedOffset += 1
                onProgress?(VideoMaskTrackingProgress(completedSamples: completedOffset, totalSamples: totalSamples))
                continue
            }

            let observation = VNDetectedObjectObservation(boundingBox: currentVisionBox)
            let request = VNTrackObjectRequest(detectedObjectObservation: observation)
            request.trackingLevel = .fast

            do {
                try sequenceHandler.perform([request], on: cgImage, orientation: .up)
                if let tracked = request.results?.first as? VNDetectedObjectObservation,
                   tracked.confidence >= 0.25 {
                    let candidate = fromVisionRect(tracked.boundingBox)
                    // 平滑抑抖：防止单帧误跳导致蒙版瞬移
                    let smoothed = VideoMaskNormalizedRect(
                        x: lastValidBounds.x * 0.25 + candidate.x * 0.75,
                        y: lastValidBounds.y * 0.25 + candidate.y * 0.75,
                        width: lastValidBounds.width * 0.35 + candidate.width * 0.65,
                        height: lastValidBounds.height * 0.35 + candidate.height * 0.65
                    )
                    lastValidBounds = smoothed
                    currentVisionBox = toVisionRect(smoothed)
                    results.append(
                        VideoMaskTransformKeyframe(
                            timeSeconds: sampleTime,
                            centerX: smoothed.centerX,
                            centerY: smoothed.centerY,
                            width: smoothed.width,
                            height: smoothed.height,
                            confidence: Double(tracked.confidence)
                        )
                    )
                } else {
                    results.append(
                        VideoMaskTransformKeyframe(
                            timeSeconds: sampleTime,
                            centerX: lastValidBounds.centerX,
                            centerY: lastValidBounds.centerY,
                            width: lastValidBounds.width,
                            height: lastValidBounds.height,
                            confidence: 0.2
                        )
                    )
                }
            } catch {
                results.append(
                    VideoMaskTransformKeyframe(
                        timeSeconds: sampleTime,
                        centerX: lastValidBounds.centerX,
                        centerY: lastValidBounds.centerY,
                        width: lastValidBounds.width,
                        height: lastValidBounds.height,
                        confidence: 0.15
                    )
                )
            }

            completedOffset += 1
            onProgress?(VideoMaskTrackingProgress(completedSamples: completedOffset, totalSamples: totalSamples))
        }

        return results
    }

    // MARK: - Vision 人物与主体分割

    private static func generatePersonMask(from frameImage: CGImage) -> VideoMaskGenerationResult? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(cgImage: frameImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else { return nil }
            let pixelBuffer = observation.pixelBuffer
            guard let (maskCG, bounds, coverage) = extractGrayscaleMask(from: pixelBuffer),
                  coverage > 0.008 else {
                return nil
            }
            return VideoMaskGenerationResult(
                maskImage: maskCG,
                bounds: bounds,
                confidence: min(1.0, max(0.55, coverage * 3.0)),
                summary: "已自动识别人物蒙版"
            )
        } catch {
            return nil
        }
    }

    private static func generateForegroundSubjectMask(
        from frameImage: CGImage,
        seedBox: VideoMaskNormalizedRect?,
        kind: VideoMaskKind
    ) -> VideoMaskGenerationResult? {
        if #available(iOS 17.0, *) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: frameImage, orientation: .up, options: [:])
            do {
                try handler.perform([request])
                guard let observation = request.results?.first,
                      !observation.allInstances.isEmpty else {
                    return nil
                }

                let selectedInstances: IndexSet
                if let seedBox {
                    selectedInstances = pickBestInstance(
                        observation: observation,
                        seedBox: seedBox,
                        handler: handler
                    ) ?? observation.allInstances
                } else {
                    selectedInstances = observation.allInstances
                }

                let pixelBuffer = try observation.generateScaledMaskForImage(
                    forInstances: selectedInstances,
                    from: handler
                )
                guard let (maskCG, bounds, coverage) = extractGrayscaleMask(from: pixelBuffer),
                      coverage > 0.005 else {
                    return nil
                }
                let label = kind == .object ? "特写物品" : "主体"
                return VideoMaskGenerationResult(
                    maskImage: maskCG,
                    bounds: bounds,
                    confidence: min(1.0, max(0.6, coverage * 2.5)),
                    summary: "已自动识别\(label)蒙版"
                )
            } catch {
                return nil
            }
        }
        return nil
    }

    @available(iOS 17.0, *)
    private static func pickBestInstance(
        observation: VNInstanceMaskObservation,
        seedBox: VideoMaskNormalizedRect,
        handler: VNImageRequestHandler
    ) -> IndexSet? {
        var bestIndex: Int?
        var bestDistance = Double.greatestFiniteMagnitude
        for idx in observation.allInstances {
            let set = IndexSet(integer: idx)
            guard let pb = try? observation.generateScaledMaskForImage(forInstances: set, from: handler),
                  let (_, bounds, coverage) = extractGrayscaleMask(from: pb),
                  coverage > 0.003 else {
                continue
            }
            let dx = bounds.centerX - seedBox.centerX
            let dy = bounds.centerY - seedBox.centerY
            let dist = dx * dx + dy * dy
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = idx
            }
        }
        if let bestIndex {
            return IndexSet(integer: bestIndex)
        }
        return nil
    }

    // MARK: - 轻量语义场景识别（天空 / 海面湖面 / 山川）

    private enum SemanticSceneTarget {
        case sky
        case water
        case mountain
    }

    private static func generateSemanticSceneMask(
        from frameImage: CGImage,
        scene: SemanticSceneTarget
    ) -> VideoMaskGenerationResult {
        let size = maskCanvasSize
        var rgba = [UInt8](repeating: 0, count: size * size * 4)
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &rgba,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: rgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .medium
            ctx.draw(frameImage, in: CGRect(x: 0, y: 0, width: size, height: size))
        }

        var rawMask = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            let ny = Float(y) / Float(max(1, size - 1))
            for x in 0..<size {
                let idx = (y * size + x) * 4
                let r = Float(rgba[idx]) / 255.0
                let g = Float(rgba[idx + 1]) / 255.0
                let b = Float(rgba[idx + 2]) / 255.0
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let delta = maxC - minC
                let sat = maxC > 1e-4 ? (delta / maxC) : 0.0
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

                let score: Float
                switch scene {
                case .sky:
                    // 天空：位于画面上中区，偏蓝/青或明亮低饱和云层
                    let spatial = smoothstep(0.72, 0.20, ny)
                    let blueSky = smoothstep(0.02, 0.14, b - r) * smoothstep(0.22, 0.55, luma)
                    let brightCloud = smoothstep(0.55, 0.82, luma) * smoothstep(0.28, 0.06, sat)
                    score = spatial * max(blueSky, brightCloud * 0.92)

                case .water:
                    // 海面/湖面：位于画面中下区，偏蓝青/青绿或反光水面
                    let spatial = smoothstep(0.22, 0.55, ny)
                    let blueTeal = smoothstep(-0.02, 0.12, max(b, g) - r) * smoothstep(0.08, 0.78, luma)
                    let reflective = smoothstep(0.25, 0.70, luma) * smoothstep(0.35, 0.05, sat) * smoothstep(0.45, 0.72, ny)
                    score = spatial * max(blueTeal, reflective * 0.75)

                case .mountain:
                    // 山川：位于画面中景带，排除高亮天空，匹配青灰/蓝灰/林绿/岩土色调
                    let bandTop = smoothstep(0.10, 0.30, ny)
                    let bandBot = smoothstep(0.92, 0.62, ny)
                    let spatial = bandTop * bandBot
                    let notBrightSky = smoothstep(0.84, 0.58, luma)
                    let foliageOrEarth = smoothstep(0.06, 0.42, luma) * (1.0 - smoothstep(0.65, 0.95, sat))
                    score = spatial * notBrightSky * foliageOrEarth
                }
                rawMask[y * size + x] = min(max(score, 0.0), 1.0)
            }
        }

        let blurred = boxBlur(rawMask, width: size, height: size, radius: 3)
        let (maskCG, bounds, coverage) = makeGrayscaleCGImage(from: blurred, width: size, height: size)

        let title: String
        switch scene {
        case .sky: title = "天空"
        case .water: title = "海面/湖面"
        case .mountain: title = "山川"
        }

        if coverage < 0.01 {
            let fallback: VideoMaskNormalizedRect
            switch scene {
            case .sky: fallback = VideoMaskNormalizedRect(x: 0.0, y: 0.0, width: 1.0, height: 0.45)
            case .water: fallback = VideoMaskNormalizedRect(x: 0.0, y: 0.52, width: 1.0, height: 0.48)
            case .mountain: fallback = VideoMaskNormalizedRect(x: 0.05, y: 0.25, width: 0.90, height: 0.45)
            }
            return generateSoftBoxMask(bounds: fallback, summary: "已生成\(title)区域默认选区")
        }

        return VideoMaskGenerationResult(
            maskImage: maskCG,
            bounds: bounds,
            confidence: min(1.0, max(0.5, coverage * 2.2)),
            summary: "已自动识别\(title)蒙版"
        )
    }

    // MARK: - 快速框选与魔术笔栅格化

    public static func generateSoftBoxMask(
        bounds: VideoMaskNormalizedRect,
        summary: String = "已更新框选蒙版"
    ) -> VideoMaskGenerationResult {
        let size = maskCanvasSize
        var data = [Float](repeating: 0, count: size * size)
        let cx = Float(bounds.centerX)
        let cy = Float(bounds.centerY)
        let rx = max(0.02, Float(bounds.width) * 0.5)
        let ry = max(0.02, Float(bounds.height) * 0.5)

        for y in 0..<size {
            let ny = Float(y) / Float(max(1, size - 1))
            let dy = abs(ny - cy) / ry
            for x in 0..<size {
                let nx = Float(x) / Float(max(1, size - 1))
                let dx = abs(nx - cx) / rx
                // 圆角矩形距离场（比纯硬矩形更自然，贴合物体轮廓）
                let qx = max(dx - 0.72, 0.0)
                let qy = max(dy - 0.72, 0.0)
                let dist = hypot(qx, qy) / 0.28
                let alpha = 1.0 - smoothstep(0.65, 1.05, dist)
                data[y * size + x] = alpha
            }
        }

        let (cg, _, _) = makeGrayscaleCGImage(from: data, width: size, height: size)
        return VideoMaskGenerationResult(
            maskImage: cg,
            bounds: bounds,
            confidence: 1.0,
            summary: summary
        )
    }

    public static func generateBrushMask(points: [VideoMaskBrushPoint]) -> VideoMaskGenerationResult {
        let size = maskCanvasSize
        var data = [Float](repeating: 0, count: size * size)

        for pt in points {
            let px = Float(pt.x) * Float(size - 1)
            let py = Float(pt.y) * Float(size - 1)
            let rad = max(3.0, Float(pt.radius) * Float(size))
            let minX = max(0, Int(floor(px - rad)))
            let maxX = min(size - 1, Int(ceil(px + rad)))
            let minY = max(0, Int(floor(py - rad)))
            let maxY = min(size - 1, Int(ceil(py + rad)))

            for y in minY...maxY {
                let dy = Float(y) - py
                for x in minX...maxX {
                    let dx = Float(x) - px
                    let d = hypot(dx, dy) / rad
                    if d < 1.0 {
                        let falloff = 1.0 - smoothstep(0.45, 1.0, d)
                        let idx = y * size + x
                        if falloff > data[idx] {
                            data[idx] = falloff
                        }
                    }
                }
            }
        }

        let (cg, bounds, _) = makeGrayscaleCGImage(from: data, width: size, height: size)
        return VideoMaskGenerationResult(
            maskImage: cg,
            bounds: bounds,
            confidence: 1.0,
            summary: "已生成魔术笔圈选蒙版"
        )
    }

    // MARK: - 内部像素工具

    private static func extractGrayscaleMask(from pixelBuffer: CVPixelBuffer) -> (CGImage, VideoMaskNormalizedRect, Double)? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let fullCG = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }

        let size = maskCanvasSize
        var bytes = [UInt8](repeating: 0, count: size * size)
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &bytes,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(fullCG, in: CGRect(x: 0, y: 0, width: size, height: size))

        var minX = size
        var minY = size
        var maxX = 0
        var maxY = 0
        var activeCount = 0

        for y in 0..<size {
            for x in 0..<size {
                if bytes[y * size + x] >= 48 {
                    activeCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard let resizedCG = ctx.makeImage() else { return nil }
        let coverage = Double(activeCount) / Double(size * size)
        let bounds: VideoMaskNormalizedRect
        if activeCount > 0 && maxX >= minX && maxY >= minY {
            bounds = VideoMaskNormalizedRect(
                x: Double(minX) / Double(size),
                y: Double(minY) / Double(size),
                width: Double(maxX - minX + 1) / Double(size),
                height: Double(maxY - minY + 1) / Double(size)
            )
        } else {
            bounds = .defaultCenter
        }
        return (resizedCG, bounds, coverage)
    }

    private static func makeGrayscaleCGImage(
        from values: [Float],
        width: Int,
        height: Int
    ) -> (CGImage, VideoMaskNormalizedRect, Double) {
        var bytes = [UInt8](repeating: 0, count: width * height)
        var minX = width
        var minY = height
        var maxX = 0
        var maxY = 0
        var activeCount = 0

        for y in 0..<height {
            for x in 0..<width {
                let v = min(max(values[y * width + x], 0.0), 1.0)
                let b = UInt8(v * 255.0)
                bytes[y * width + x] = b
                if b >= 48 {
                    activeCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        let graySpace = CGColorSpaceCreateDeviceGray()
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: graySpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!

        let coverage = Double(activeCount) / Double(width * height)
        let bounds: VideoMaskNormalizedRect
        if activeCount > 0 && maxX >= minX && maxY >= minY {
            bounds = VideoMaskNormalizedRect(
                x: Double(minX) / Double(width),
                y: Double(minY) / Double(height),
                width: Double(maxX - minX + 1) / Double(width),
                height: Double(maxY - minY + 1) / Double(height)
            )
        } else {
            bounds = .defaultCenter
        }
        return (cg, bounds, coverage)
    }

    private static func boxBlur(_ input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var temp = [Float](repeating: 0, count: width * height)
        var output = [Float](repeating: 0, count: width * height)
        let window = Float(radius * 2 + 1)

        // Horizontal pass
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                var sum: Float = 0
                for dx in -radius...radius {
                    let sx = min(max(x + dx, 0), width - 1)
                    sum += input[row + sx]
                }
                temp[row + x] = sum / window
            }
        }
        // Vertical pass
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for dy in -radius...radius {
                    let sy = min(max(y + dy, 0), height - 1)
                    sum += temp[sy * width + x]
                }
                output[y * width + x] = sum / window
            }
        }
        return output
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let denom = edge1 - edge0
        if abs(denom) < 1e-6 { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(max((x - edge0) / denom, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Top-left normalized rect -> Vision bottom-left CGRect
    private static func toVisionRect(_ rect: VideoMaskNormalizedRect) -> CGRect {
        CGRect(
            x: rect.x,
            y: max(0.0, 1.0 - rect.y - rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    /// Vision bottom-left CGRect -> Top-left normalized rect
    private static func fromVisionRect(_ rect: CGRect) -> VideoMaskNormalizedRect {
        VideoMaskNormalizedRect(
            x: Double(rect.origin.x),
            y: Double(max(0.0, 1.0 - rect.origin.y - rect.size.height)),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }
}
