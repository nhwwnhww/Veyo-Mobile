import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Three-tier adjustable strictness for smart face-focus photo culling.
public enum PhotoFilterIntensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case high
    case medium
    case low

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .high: "高 · 全员合焦"
        case .medium: "中 · 单人合焦"
        case .low: "低 · 宽松保底"
        }
    }

    public var shortTitle: String {
        switch self {
        case .high: "高强度"
        case .medium: "中强度"
        case .low: "低强度"
        }
    }

    public var ruleDescription: String {
        switch self {
        case .high: "画面中所有主体人脸都必须清晰合焦才通过"
        case .medium: "只要有任意 1 张主体人脸清晰合焦即可通过"
        case .low: "只要画面未严重跑焦或剧烈糊片即可勉强通过"
        }
    }

    public var facePassThreshold: Double {
        switch self {
        case .high: 62.0
        case .medium: 56.0
        case .low: 34.0
        }
    }

    public var globalPassThreshold: Double {
        switch self {
        case .high: 60.0
        case .medium: 48.0
        case .low: 32.0
        }
    }
}

public struct PhotoFilterOptions: Equatable, Codable, Sendable {
    public var intensity: PhotoFilterIntensity
    public var ignoreBackgroundFaces: Bool
    public var checkClosedEyes: Bool

    public init(
        intensity: PhotoFilterIntensity = .high,
        ignoreBackgroundFaces: Bool = true,
        checkClosedEyes: Bool = true
    ) {
        self.intensity = intensity
        self.ignoreBackgroundFaces = ignoreBackgroundFaces
        self.checkClosedEyes = checkClosedEyes
    }
}

public struct DetectedFaceFocusResult: Identifiable, Equatable, Sendable {
    public let id: Int
    /// Vision normalized bounding box (origin bottom-left, range 0...1).
    public let normalizedBoundingBox: CGRect
    /// Combined 0...100 focus quality score.
    public let focusScore: Double
    /// Raw optical sharpness score 0...100 (eye-weighted Laplacian + Sobel).
    public let sharpnessScore: Double
    /// Optional Apple Vision capture quality 0...100.
    public let captureQualityScore: Double?
    /// True if eye landmarks indicate eyes are likely closed/blinking.
    public let isEyesClosed: Bool
    /// True if face is tiny relative to frame or primary subject (likely background passerby).
    public let isBackgroundPasserby: Bool
    /// Face bounding box area ratio relative to full image.
    public let areaRatio: Double
    /// High-resolution cropped face JPEG data for Leica-style 1:1 inspection strip.
    public let cropJPEGData: Data?

    public init(
        id: Int,
        normalizedBoundingBox: CGRect,
        focusScore: Double,
        sharpnessScore: Double,
        captureQualityScore: Double?,
        isEyesClosed: Bool,
        isBackgroundPasserby: Bool,
        areaRatio: Double,
        cropJPEGData: Data?
    ) {
        self.id = id
        self.normalizedBoundingBox = normalizedBoundingBox
        self.focusScore = focusScore
        self.sharpnessScore = sharpnessScore
        self.captureQualityScore = captureQualityScore
        self.isEyesClosed = isEyesClosed
        self.isBackgroundPasserby = isBackgroundPasserby
        self.areaRatio = areaRatio
        self.cropJPEGData = cropJPEGData
    }

    /// Evaluates whether this single face passes under the active options.
    public func passes(under options: PhotoFilterOptions) -> Bool {
        if options.checkClosedEyes && isEyesClosed && options.intensity != .low {
            return false
        }
        return focusScore >= options.intensity.facePassThreshold
    }

    /// Converts Vision bottom-left normalized rect to SwiftUI top-left rect within an image display rect.
    public func displayRect(in imageRect: CGRect) -> CGRect {
        let x = imageRect.minX + normalizedBoundingBox.minX * imageRect.width
        let y = imageRect.minY + (1.0 - normalizedBoundingBox.maxY) * imageRect.height
        let w = normalizedBoundingBox.width * imageRect.width
        let h = normalizedBoundingBox.height * imageRect.height
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

public struct PhotoFilterDecision: Equatable, Sendable {
    public let passed: Bool
    public let reason: String
    public let headlineScore: Double
    public let evaluatedFaceCount: Int
    public let sharpFaceCount: Int
    public let closedEyeCount: Int
    public let ignoredBackgroundCount: Int

    public init(
        passed: Bool,
        reason: String,
        headlineScore: Double,
        evaluatedFaceCount: Int,
        sharpFaceCount: Int,
        closedEyeCount: Int,
        ignoredBackgroundCount: Int
    ) {
        self.passed = passed
        self.reason = reason
        self.headlineScore = headlineScore
        self.evaluatedFaceCount = evaluatedFaceCount
        self.sharpFaceCount = sharpFaceCount
        self.closedEyeCount = closedEyeCount
        self.ignoredBackgroundCount = ignoredBackgroundCount
    }
}

public struct PhotoFocusAnalysisResult: Equatable, Sendable {
    public let assetID: UUID
    public let hasHumanSubject: Bool
    public let faces: [DetectedFaceFocusResult]
    public let globalSharpnessScore: Double

    public init(
        assetID: UUID,
        hasHumanSubject: Bool,
        faces: [DetectedFaceFocusResult],
        globalSharpnessScore: Double
    ) {
        self.assetID = assetID
        self.hasHumanSubject = hasHumanSubject
        self.faces = faces
        self.globalSharpnessScore = globalSharpnessScore
    }

    public func evaluate(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        let activeFaces: [DetectedFaceFocusResult]
        let ignoredCount: Int
        if options.ignoreBackgroundFaces {
            let primary = faces.filter { !$0.isBackgroundPasserby }
            if primary.isEmpty && !faces.isEmpty {
                // If every face was small (e.g. distant environmental portrait), keep the largest one
                activeFaces = [faces[0]]
                ignoredCount = max(0, faces.count - 1)
            } else {
                activeFaces = primary
                ignoredCount = faces.count - primary.count
            }
        } else {
            activeFaces = faces
            ignoredCount = 0
        }

        // Case 1: Photo contains detected faces -> prioritize face-focus evaluation
        if !activeFaces.isEmpty {
            let passingFaces = activeFaces.filter { $0.passes(under: options) }
            let closedCount = activeFaces.filter(\.isEyesClosed).count
            let minScore = activeFaces.map(\.focusScore).min() ?? 0
            let maxScore = activeFaces.map(\.focusScore).max() ?? 0
            let avgScore = activeFaces.map(\.focusScore).reduce(0, +) / Double(activeFaces.count)

            switch options.intensity {
            case .high:
                let allPassed = passingFaces.count == activeFaces.count
                let reason: String
                if allPassed {
                    reason = "全员合焦 (\(passingFaces.count)/\(activeFaces.count) 张人脸清晰)"
                } else if options.checkClosedEyes && closedCount > 0 {
                    reason = "检测到 \(closedCount) 人闭眼，未通过高强度筛选"
                } else {
                    reason = "仅 \(passingFaces.count)/\(activeFaces.count) 张人脸合焦（高强度要求全员合焦）"
                }
                return PhotoFilterDecision(
                    passed: allPassed,
                    reason: reason,
                    headlineScore: minScore,
                    evaluatedFaceCount: activeFaces.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )

            case .medium:
                let anyPassed = !passingFaces.isEmpty
                let reason: String
                if anyPassed {
                    reason = "主脸合焦 (\(passingFaces.count)/\(activeFaces.count) 张人脸清晰)"
                } else if options.checkClosedEyes && closedCount == activeFaces.count {
                    reason = "检测到人物闭眼，建议复核"
                } else {
                    reason = "全部人脸清晰度不足 (最高 \(Int(maxScore.rounded())) 分)"
                }
                return PhotoFilterDecision(
                    passed: anyPassed,
                    reason: reason,
                    headlineScore: maxScore,
                    evaluatedFaceCount: activeFaces.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )

            case .low:
                let bestSignal = max(maxScore, globalSharpnessScore)
                let passed = bestSignal >= options.intensity.facePassThreshold
                let reason = passed
                    ? "画面清晰度可用 (评分 \(Int(bestSignal.rounded())) 分)"
                    : "画面明显失焦或手抖模糊 (\(Int(bestSignal.rounded())) 分)"
                return PhotoFilterDecision(
                    passed: passed,
                    reason: reason,
                    headlineScore: avgScore > 0 ? max(avgScore, bestSignal) : bestSignal,
                    evaluatedFaceCount: activeFaces.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )
            }
        }

        // Case 2: No faces detected (landscape / still life / back-of-head portrait) -> global sharpness fallback
        let passed = globalSharpnessScore >= options.intensity.globalPassThreshold
        let subjectTag = hasHumanSubject ? "检测到人物背影/远景" : "未检测到人脸"
        let reason = passed
            ? "\(subjectTag) · 主体清晰 (\(Int(globalSharpnessScore.rounded())) 分)"
            : "\(subjectTag) · 画面整体偏糊 (\(Int(globalSharpnessScore.rounded())) 分)"

        return PhotoFilterDecision(
            passed: passed,
            reason: reason,
            headlineScore: globalSharpnessScore,
            evaluatedFaceCount: 0,
            sharpFaceCount: 0,
            closedEyeCount: 0,
            ignoredBackgroundCount: 0
        )
    }
}

/// High-precision on-device Vision + Optical Sharpness photo culling engine.
/// Designed to run off the main actor inside bounded concurrency TaskGroups.
public struct PhotoFocusCullingEngine: Sendable {
    public init() {}

    public func analyze(cgImage: CGImage, assetID: UUID) -> PhotoFocusAnalysisResult {
        autoreleasepool {
            let width = cgImage.width
            let height = cgImage.height
            guard width >= 16, height >= 16 else {
                return PhotoFocusAnalysisResult(
                    assetID: assetID,
                    hasHumanSubject: false,
                    faces: [],
                    globalSharpnessScore: 0
                )
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let landmarksReq = VNDetectFaceLandmarksRequest()
            let qualityReq = VNDetectFaceCaptureQualityRequest()

            do {
                try handler.perform([landmarksReq, qualityReq])
            } catch {
                // Fallback to rectangle-only if landmarks fail on unusual image
                let rectReq = VNDetectFaceRectanglesRequest()
                try? handler.perform([rectReq])
            }

            let landmarkFaces = (landmarksReq.results ?? [])
                .filter { $0.boundingBox.width > 0.002 && $0.boundingBox.height > 0.002 }
                .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }

            let qualityFaces = qualityReq.results ?? []

            // Compute global center/subject sharpness for non-portrait fallback & low-intensity rescue
            let globalSharpness = computeGlobalSharpness(in: cgImage)

            if landmarkFaces.isEmpty {
                let humanReq = VNDetectHumanRectanglesRequest()
                humanReq.upperBodyOnly = false
                try? handler.perform([humanReq])
                let hasHuman = (humanReq.results ?? []).contains { $0.confidence >= 0.5 }
                return PhotoFocusAnalysisResult(
                    assetID: assetID,
                    hasHumanSubject: hasHuman,
                    faces: [],
                    globalSharpnessScore: globalSharpness
                )
            }

            let topFaces = Array(landmarkFaces.prefix(10))
            let largestArea = Double(topFaces[0].boundingBox.width * topFaces[0].boundingBox.height)
            var faceResults: [DetectedFaceFocusResult] = []
            faceResults.reserveCapacity(topFaces.count)

            for (index, face) in topFaces.enumerated() {
                let box = face.boundingBox
                let areaRatio = Double(box.width * box.height)
                let isPasserby = (areaRatio < 0.0045) || (topFaces.count > 1 && areaRatio < largestArea * 0.20)

                // Match Vision capture quality observation by highest IoU
                let matchedQuality: Double? = bestMatchingQuality(for: box, in: qualityFaces).map { Double($0) * 100.0 }

                // Compute eye-weighted optical sharpness on the full-resolution CGImage
                let faceSharpness = computeFaceSharpness(in: cgImage, face: face)

                // Detect closed eyes from landmarks (Eye Aspect Ratio)
                let eyesClosed = detectClosedEyes(face: face)

                // Blend optical sharpness (primary) + Apple capture quality (tie-breaker)
                let combinedScore: Double
                if let q = matchedQuality {
                    combinedScore = min(100.0, max(0.0, faceSharpness * 0.78 + q * 0.22))
                } else {
                    combinedScore = faceSharpness
                }

                // Extract Leica-style 1:1 high-res face crop JPEG
                let cropData = makeFaceCropJPEG(from: cgImage, normalizedBox: box, maxSide: 260)

                faceResults.append(DetectedFaceFocusResult(
                    id: index + 1,
                    normalizedBoundingBox: box,
                    focusScore: combinedScore,
                    sharpnessScore: faceSharpness,
                    captureQualityScore: matchedQuality,
                    isEyesClosed: eyesClosed,
                    isBackgroundPasserby: isPasserby,
                    areaRatio: areaRatio,
                    cropJPEGData: cropData
                ))
            }

            return PhotoFocusAnalysisResult(
                assetID: assetID,
                hasHumanSubject: true,
                faces: faceResults,
                globalSharpnessScore: globalSharpness
            )
        }
    }

    // MARK: - Optical Sharpness (Laplacian Variance + Sobel Gradient)

    private func computeFaceSharpness(in cgImage: CGImage, face: VNFaceObservation) -> Double {
        let box = face.boundingBox
        let faceRect = pixelRect(forNormalizedVisionRect: box, imageWidth: cgImage.width, imageHeight: cgImage.height)
        let wholeFaceScore = computeRegionSharpness(in: cgImage, pixelRect: faceRect)

        // If eye landmarks are available, weight the eyes at 60% because sharp eyes define portrait focus
        var eyeScores: [Double] = []
        if let leftEye = face.landmarks?.leftEye, let rect = landmarkPixelRect(leftEye, inFaceBox: box, imageWidth: cgImage.width, imageHeight: cgImage.height) {
            eyeScores.append(computeRegionSharpness(in: cgImage, pixelRect: rect))
        }
        if let rightEye = face.landmarks?.rightEye, let rect = landmarkPixelRect(rightEye, inFaceBox: box, imageWidth: cgImage.width, imageHeight: cgImage.height) {
            eyeScores.append(computeRegionSharpness(in: cgImage, pixelRect: rect))
        }

        if !eyeScores.isEmpty {
            let bestEye = eyeScores.max() ?? wholeFaceScore
            let avgEye = eyeScores.reduce(0, +) / Double(eyeScores.count)
            let eyeComponent = bestEye * 0.65 + avgEye * 0.35
            return min(100.0, max(0.0, eyeComponent * 0.60 + wholeFaceScore * 0.40))
        }
        return wholeFaceScore
    }

    private func computeGlobalSharpness(in cgImage: CGImage) -> Double {
        let w = cgImage.width
        let h = cgImage.height
        // Evaluate central 56% region (where primary subject usually lives, avoiding soft edges)
        let insetX = Int(Double(w) * 0.22)
        let insetY = Int(Double(h) * 0.22)
        let centerRect = CGRect(x: insetX, y: insetY, width: max(16, w - insetX * 2), height: max(16, h - insetY * 2))
        return computeRegionSharpness(in: cgImage, pixelRect: centerRect)
    }

    private func computeRegionSharpness(in cgImage: CGImage, pixelRect: CGRect) -> Double {
        let clamped = pixelRect.intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)).integral
        guard clamped.width >= 10, clamped.height >= 10,
              let cropped = cgImage.cropping(to: clamped) else {
            return 0
        }

        // Normalize evaluation canvas to at most 192px on long edge so sharpness is comparable across face sizes
        let srcW = cropped.width
        let srcH = cropped.height
        let maxEvalSide = 192
        let evalW: Int
        let evalH: Int
        if max(srcW, srcH) > maxEvalSide {
            let scale = Double(maxEvalSide) / Double(max(srcW, srcH))
            evalW = max(12, Int((Double(srcW) * scale).rounded()))
            evalH = max(12, Int((Double(srcH) * scale).rounded()))
        } else {
            evalW = srcW
            evalH = srcH
        }

        var gray = [UInt8](repeating: 0, count: evalW * evalH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: evalW,
                      height: evalH,
                      bitsPerComponent: 8,
                      bytesPerRow: evalW,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: evalW, height: evalH))
            return true
        }
        guard rendered else { return 0 }

        // Compute 3x3 Laplacian variance + Sobel gradient energy + local standard deviation
        var lapSum = 0.0
        var lapSqSum = 0.0
        var gradSum = 0.0
        var lumaSum = 0.0
        var lumaSqSum = 0.0
        var count = 0

        for y in 1..<(evalH - 1) {
            let rowPrev = (y - 1) * evalW
            let rowCurr = y * evalW
            let rowNext = (y + 1) * evalW
            for x in 1..<(evalW - 1) {
                let c = Double(gray[rowCurr + x])
                let u = Double(gray[rowPrev + x])
                let d = Double(gray[rowNext + x])
                let l = Double(gray[rowCurr + x - 1])
                let r = Double(gray[rowCurr + x + 1])

                // 4-neighbor Laplacian
                let lap = (u + d + l + r) - 4.0 * c
                lapSum += lap
                lapSqSum += lap * lap

                // Central difference gradient magnitude
                let gx = r - l
                let gy = d - u
                gradSum += sqrt(gx * gx + gy * gy)

                lumaSum += c
                lumaSqSum += c * c
                count += 1
            }
        }

        guard count > 0 else { return 0 }
        let n = Double(count)
        let lapMean = lapSum / n
        let lapVariance = max(0.0, lapSqSum / n - lapMean * lapMean)
        let meanGrad = gradSum / n
        let lumaMean = lumaSum / n
        let lumaStd = max(8.0, sqrt(max(0.0, lumaSqSum / n - lumaMean * lumaMean)))

        // Contrast-normalized high-frequency energy so low-contrast scenes aren't unfairly crushed
        let normalizedLap = sqrt(lapVariance) / (lumaStd * 0.45 + 6.0)
        let normalizedGrad = meanGrad / (lumaStd * 0.70 + 8.0)

        // Calibrated perceptual mapping to 0...100:
        // Blurry/defocused faces typically yield combinedMetric ~0.12-0.32 -> 18-45 pts
        // Crisp in-focus faces typically yield combinedMetric ~0.55-1.15 -> 68-95 pts
        let combinedMetric = normalizedLap * 0.62 + normalizedGrad * 0.38
        let score = 100.0 * (1.0 - exp(-2.15 * max(0.0, combinedMetric - 0.06)))
        return min(100.0, max(0.0, score))
    }

    // MARK: - Closed-Eye Detection (Eye Aspect Ratio)

    private func detectClosedEyes(face: VNFaceObservation) -> Bool {
        guard let landmarks = face.landmarks else { return false }
        let leftEAR = eyeAspectRatio(for: landmarks.leftEye)
        let rightEAR = eyeAspectRatio(for: landmarks.rightEye)

        switch (leftEAR, rightEAR) {
        case let (l?, r?):
            // Both eyes must be clearly squinted/closed to flag blink
            return (l < 0.16 && r < 0.16) || ((l + r) * 0.5 < 0.145)
        case let (l?, nil):
            return l < 0.14
        case let (nil, r?):
            return r < 0.14
        case (nil, nil):
            return false
        }
    }

    private func eyeAspectRatio(for region: VNFaceLandmarkRegion2D?) -> Double? {
        guard let region, region.pointCount >= 4 else { return nil }
        let pts = region.normalizedPoints
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in pts {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let width = Double(maxX - minX)
        let height = Double(maxY - minY)
        guard width > 0.01 else { return nil }
        return height / width
    }

    // MARK: - Leica-Style 1:1 Face Crop Extraction

    private func makeFaceCropJPEG(from cgImage: CGImage, normalizedBox: CGRect, maxSide: Int) -> Data? {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let rawRect = pixelRect(forNormalizedVisionRect: normalizedBox, imageWidth: cgImage.width, imageHeight: cgImage.height)

        // Expand into a clean square with 28% breathing room around the face
        let side = max(rawRect.width, rawRect.height) * 1.56
        let cx = rawRect.midX
        let cy = rawRect.midY
        let square = CGRect(x: cx - side * 0.5, y: cy - side * 0.5, width: side, height: side)
            .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
            .integral

        guard square.width >= 12, square.height >= 12,
              let cropped = cgImage.cropping(to: square) else {
            return nil
        }

        let targetSide = min(maxSide, max(cropped.width, cropped.height))
        let scale = CGFloat(targetSide) / CGFloat(max(cropped.width, cropped.height))
        let outW = max(16, Int((CGFloat(cropped.width) * scale).rounded()))
        let outH = max(16, Int((CGFloat(cropped.height) * scale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let resized = ctx.makeImage() else { return nil }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, resized, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Geometry Helpers

    private func pixelRect(forNormalizedVisionRect rect: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        let w = CGFloat(imageWidth)
        let h = CGFloat(imageHeight)
        let x = rect.minX * w
        let y = (1.0 - rect.maxY) * h
        return CGRect(x: x, y: y, width: rect.width * w, height: rect.height * h)
    }

    private func landmarkPixelRect(
        _ region: VNFaceLandmarkRegion2D,
        inFaceBox faceBox: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        guard region.pointCount >= 2 else { return nil }
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in region.normalizedPoints {
            let nx = faceBox.minX + p.x * faceBox.width
            let ny = faceBox.minY + p.y * faceBox.height
            if nx < minX { minX = nx }
            if nx > maxX { maxX = nx }
            if ny < minY { minY = ny }
            if ny > maxY { maxY = ny }
        }
        let raw = CGRect(x: minX, y: minY, width: max(0.001, maxX - minX), height: max(0.001, maxY - minY))
        // Pad eye box generously so eyelashes & eyebrows are included in sharpness evaluation
        let padded = raw.insetBy(dx: -raw.width * 0.45, dy: -raw.height * 0.85)
        return pixelRect(forNormalizedVisionRect: padded, imageWidth: imageWidth, imageHeight: imageHeight)
    }

    private func bestMatchingQuality(for box: CGRect, in observations: [VNFaceObservation]) -> Float? {
        var bestIoU: CGFloat = 0.25
        var bestQuality: Float?
        for obs in observations {
            let inter = box.intersection(obs.boundingBox)
            guard !inter.isNull else { continue }
            let interArea = inter.width * inter.height
            let unionArea = box.width * box.height + obs.boundingBox.width * obs.boundingBox.height - interArea
            guard unionArea > 0 else { continue }
            let iou = interArea / unionArea
            if iou > bestIoU, let q = obs.faceCaptureQuality {
                bestIoU = iou
                bestQuality = q
            }
        }
        return bestQuality
    }
}
