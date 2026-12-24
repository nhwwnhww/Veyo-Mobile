import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import VeyoMobileCore

// MARK: - Reserved CoreML Plugin Slot for Photo AI Denoise

/// Protocol for pluggable on-device CoreML photo denoise models (e.g. NAFNet / Restormer `.mlpackage`).
public protocol PhotoAIDenoiseModelProvider: Sendable {
    var modelName: String { get }
    var modelVersion: String { get }
    func denoise(image: CIImage, settings: PhotoAIDenoiseSettings, ciContext: CIContext) -> CIImage?
}

/// Thread-safe singleton registry allowing future `.mlpackage` denoise models to be plugged in at runtime.
public final class PhotoAIDenoiseModelRegistry: @unchecked Sendable {
    public static let shared = PhotoAIDenoiseModelRegistry()

    private let lock = NSLock()
    private var provider: (any PhotoAIDenoiseModelProvider)?

    private init() {}

    public func register(_ provider: any PhotoAIDenoiseModelProvider) {
        lock.lock()
        self.provider = provider
        lock.unlock()
    }

    public func unregister() {
        lock.lock()
        self.provider = nil
        lock.unlock()
    }

    public func currentProvider() -> (any PhotoAIDenoiseModelProvider)? {
        lock.lock()
        let current = provider
        lock.unlock()
        return current
    }

    public var slotStatus: AIDenoiseCoreMLSlotStatus {
        guard let current = currentProvider() else { return .unconfigured }
        return .ready(modelName: current.modelName, version: current.modelVersion)
    }
}

// MARK: - On-Device GPU Adaptive Photo AI Denoise Processor

/// Pure-GPU CoreImage/Metal multi-stage adaptive photo denoiser + fast Laplacian/MAD noise estimator.
/// Runs cleanly in `extendedLinearDisplayP3` RGBAh with zero bundled model weights and optional CoreML slot override.
public struct PhotoAIDenoiseProcessor: Sendable {
    public init() {}

    /// Estimates luma noise, chroma blotch noise, and shadow noise concentration on a downscaled proxy,
    /// returning a tailored `PhotoAIDenoiseSettings` recommendation.
    public func estimateNoise(
        in image: CIImage,
        ciContext: CIContext,
        isoHint: Double? = nil,
        isNativeRAW: Bool = false
    ) -> PhotoNoiseAnalysis {
        let extent = image.extent
        guard extent.width >= 16, extent.height >= 16 else {
            return PhotoNoiseAnalysis(
                lumaNoiseScore: 10,
                chromaNoiseScore: 8,
                shadowNoiseRatio: 0.5,
                severityLabel: "低噪点",
                recommended: PhotoAIDenoiseSettings(
                    isEnabled: true,
                    strength: 22,
                    colorStrength: 35,
                    detailPreservation: 72,
                    shadowBoost: 45
                )
            )
        }

        // Normalize origin and downscale to ~256px long edge for fast (<10ms) analysis.
        let normalized = image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let longEdge = max(extent.width, extent.height)
        let targetLong: CGFloat = 256.0
        let scale = min(1.0, targetLong / longEdge)
        let scaled = scale < 0.999
            ? normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : normalized

        let width = max(16, Int(scaled.extent.width.rounded(.down)))
        let height = max(16, Int(scaled.extent.height.rounded(.down)))
        let renderRect = CGRect(x: 0, y: 0, width: width, height: height)

        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * height)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        ciContext.render(
            scaled,
            toBitmap: &rgba,
            rowBytes: bytesPerRow,
            bounds: renderRect,
            format: .RGBA8,
            colorSpace: srgb
        )

        // Convert to luma (Y) and chroma (Cb, Cr) planes in [0, 1].
        let count = width * height
        var yPlane = [Float](repeating: 0, count: count)
        var cbPlane = [Float](repeating: 0, count: count)
        var crPlane = [Float](repeating: 0, count: count)

        for idx in 0..<count {
            let base = idx * 4
            let r = Float(rgba[base]) / 255.0
            let g = Float(rgba[base + 1]) / 255.0
            let b = Float(rgba[base + 2]) / 255.0
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            yPlane[idx] = y
            cbPlane[idx] = (b - y) * 0.5389
            crPlane[idx] = (r - y) * 0.6350
        }

        // Compute 3x3 Laplacian high-frequency residuals on smooth (non-edge) patches.
        var lumaResiduals: [Float] = []
        var chromaResiduals: [Float] = []
        var shadowLumaSum: Double = 0
        var shadowSamples: Int = 0
        var brightLumaSum: Double = 0
        var brightSamples: Int = 0
        lumaResiduals.reserveCapacity(count / 2)
        chromaResiduals.reserveCapacity(count / 2)

        for row in 1..<(height - 1) {
            let rowOffset = row * width
            for col in 1..<(width - 1) {
                let i = rowOffset + col
                let yC = yPlane[i]
                let yL = yPlane[i - 1]
                let yR = yPlane[i + 1]
                let yU = yPlane[i - width]
                let yD = yPlane[i + width]

                // Reject strong structural edges so real textures are not counted as noise.
                let grad = abs(yR - yL) + abs(yD - yU)
                if grad > 0.16 { continue }

                // 5-point discrete Laplacian residual normalized by 4.
                let lapY = abs(4.0 * yC - (yL + yR + yU + yD)) * 0.25
                let lapCb = abs(4.0 * cbPlane[i] - (cbPlane[i - 1] + cbPlane[i + 1] + cbPlane[i - width] + cbPlane[i + width])) * 0.25
                let lapCr = abs(4.0 * crPlane[i] - (crPlane[i - 1] + crPlane[i + 1] + crPlane[i - width] + crPlane[i + width])) * 0.25
                let lapChroma = (lapCb + lapCr) * 0.5

                lumaResiduals.append(lapY)
                chromaResiduals.append(lapChroma)

                if yC < 0.30 {
                    shadowLumaSum += Double(lapY)
                    shadowSamples += 1
                } else {
                    brightLumaSum += Double(lapY)
                    brightSamples += 1
                }
            }
        }

        // Robust median (50th percentile) residual scaled to 0...100.
        let medianLuma = robustMedian(lumaResiduals)
        let medianChroma = robustMedian(chromaResiduals)

        var lumaScore = min(100.0, max(0.0, Double(medianLuma) * 2800.0))
        var chromaScore = min(100.0, max(0.0, Double(medianChroma) * 4200.0))

        // Blend EXIF ISO prior if available (e.g. ISO 3200/6400+ in RAW files).
        if let iso = isoHint, iso > 0 {
            let isoScore = min(100.0, max(0.0, log2(max(100.0, iso) / 100.0) * 14.5))
            lumaScore = lumaScore * 0.72 + isoScore * 0.28
            chromaScore = chromaScore * 0.76 + isoScore * 0.24
        }
        if isNativeRAW {
            lumaScore = min(100.0, lumaScore * 1.12)
            chromaScore = min(100.0, chromaScore * 1.18)
        }

        let shadowMean = shadowSamples > 12 ? (shadowLumaSum / Double(shadowSamples)) : Double(medianLuma)
        let brightMean = brightSamples > 12 ? (brightLumaSum / Double(brightSamples)) : Double(medianLuma)
        let denom = max(1e-6, shadowMean + brightMean)
        let shadowRatio = min(max(shadowMean / denom, 0.25), 0.90)

        let combined = lumaScore * 0.65 + chromaScore * 0.35
        let severityLabel: String
        if combined < 16 {
            severityLabel = "极低噪点"
        } else if combined < 34 {
            severityLabel = "轻度噪点"
        } else if combined < 58 {
            severityLabel = "中等噪点"
        } else if combined < 78 {
            severityLabel = "高感噪点"
        } else {
            severityLabel = "极高感噪点"
        }

        let recStrength = min(88.0, max(18.0, (lumaScore * 0.85 + 12.0).rounded()))
        let recColor = min(92.0, max(30.0, (chromaScore * 1.05 + 22.0).rounded()))
        let recDetail = min(82.0, max(45.0, (78.0 - recStrength * 0.28).rounded()))
        let recShadow = min(88.0, max(35.0, (shadowRatio * 95.0).rounded()))

        let recommended = PhotoAIDenoiseSettings(
            isEnabled: true,
            strength: recStrength,
            colorStrength: recColor,
            detailPreservation: recDetail,
            shadowBoost: recShadow,
            engineMode: PhotoAIDenoiseModelRegistry.shared.slotStatus.isReady ? .coreML : .adaptiveGPU
        )

        return PhotoNoiseAnalysis(
            lumaNoiseScore: lumaScore,
            chromaNoiseScore: chromaScore,
            shadowNoiseRatio: shadowRatio,
            severityLabel: severityLabel,
            recommended: recommended
        )
    }

    /// Applies multi-stage GPU adaptive AI denoise (or registered CoreML provider when selected & available).
    public func apply(
        to inputImage: CIImage,
        settings: PhotoAIDenoiseSettings,
        ciContext: CIContext? = nil,
        subjectMask: CIImage? = nil,
        isPreview: Bool = false
    ) -> CIImage {
        guard settings.hasActiveEffect else { return inputImage }
        let extent = inputImage.extent
        guard extent.width >= 2, extent.height >= 2 else { return inputImage }

        // Optional CoreML neural model hook when user selects .coreML and a model is registered.
        if settings.engineMode == .coreML,
           let provider = PhotoAIDenoiseModelRegistry.shared.currentProvider(),
           let ctx = ciContext,
           let mlResult = provider.denoise(image: inputImage, settings: settings, ciContext: ctx) {
            return mlResult.cropped(to: extent)
        }

        let strengthNorm = min(max(settings.strength / 100.0, 0.0), 1.0)
        let colorNorm = min(max(settings.colorStrength / 100.0, 0.0), 1.0)
        let detailNorm = min(max(settings.detailPreservation / 100.0, 0.0), 1.0)
        let shadowNorm = min(max(settings.shadowBoost / 100.0, 0.0), 1.0)
        let longEdge = max(extent.width, extent.height)

        var working = inputImage

        // Stage 1: Opponent Chroma Blotch Suppression (preserves original luminance via CIColorBlendMode).
        if colorNorm > 0.005 {
            let chromaRadius = Float(max(1.8, min(14.0, longEdge * (0.0018 + 0.0042 * colorNorm))))
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = working.clampedToExtent()
            blur.radius = chromaRadius

            if let blurredChroma = blur.outputImage?.cropped(to: extent) {
                let colorBlend = CIFilter.colorBlendMode()
                colorBlend.inputImage = blurredChroma
                colorBlend.backgroundImage = working
                if let chromaClean = colorBlend.outputImage?.cropped(to: extent) {
                    let dissolve = CIFilter.dissolveTransition()
                    dissolve.inputImage = working
                    dissolve.targetImage = chromaClean
                    dissolve.time = Float(min(0.92, colorNorm * 0.88))
                    if let out = dissolve.outputImage {
                        working = out.cropped(to: extent)
                    }
                }
            }
        }

        guard strengthNorm > 0.005 else {
            return working.cropped(to: extent)
        }

        // Stage 2: Edge-Preserving Luma Denoise (CINoiseReduction + Guided Filter refinement).
        var denoised = working
        let nr = CIFilter.noiseReduction()
        nr.inputImage = working
        nr.noiseLevel = Float(0.008 + strengthNorm * 0.072)
        nr.sharpness = Float(0.22 + detailNorm * 0.58)
        if let nrOut = nr.outputImage {
            denoised = nrOut.cropped(to: extent)
        }

        // Guided edge refinement for medium-to-strong denoising (keeps sharp edges intact).
        if strengthNorm > 0.25 {
            let guidedRadius = max(2.0, min(isPreview ? 5.0 : 8.0, Double(longEdge) * 0.0025))
            let guidedEpsilon = 0.0015 + (1.0 - detailNorm) * 0.016
            if let guided = CIFilter(
                name: "CIGuidedFilter",
                parameters: [
                    "inputImage": denoised,
                    "inputGuideImage": working,
                    "inputRadius": guidedRadius,
                    "inputEpsilon": guidedEpsilon
                ]
            )?.outputImage {
                let refineMix = Float(min(0.65, (strengthNorm - 0.20) * 0.72))
                let dissolve = CIFilter.dissolveTransition()
                dissolve.inputImage = denoised
                dissolve.targetImage = guided.cropped(to: extent)
                dissolve.time = refineMix
                if let out = dissolve.outputImage {
                    denoised = out.cropped(to: extent)
                }
            }
        }

        // Stage 3: Shadow-Weighted Adaptive Blending (stronger denoise in shadows, gentle in bright detail).
        let shadowMask = buildAdaptiveBlendMask(
            from: working,
            extent: extent,
            baseWeight: 0.42 + 0.52 * strengthNorm,
            shadowBoost: shadowNorm,
            subjectMask: subjectMask,
            detailPreservation: detailNorm
        )

        var blended = denoised
        if let shadowMask {
            let maskBlend = CIFilter.blendWithMask()
            maskBlend.inputImage = denoised
            maskBlend.backgroundImage = working
            maskBlend.maskImage = shadowMask
            if let out = maskBlend.outputImage {
                blended = out.cropped(to: extent)
            }
        }

        // Stage 4: Subtle Micro-Detail Recovery so skin/foliage/hair stays natural.
        if detailNorm > 0.20 && strengthNorm > 0.15 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = blended.clampedToExtent()
            sharpen.sharpness = Float(detailNorm * strengthNorm * 0.34)
            sharpen.radius = Float(max(1.0, min(2.4, longEdge * 0.0012)))
            if let out = sharpen.outputImage {
                blended = out.cropped(to: extent)
            }
        }

        return blended.cropped(to: extent)
    }

    // MARK: - Private Helpers

    private func buildAdaptiveBlendMask(
        from image: CIImage,
        extent: CGRect,
        baseWeight: Double,
        shadowBoost: Double,
        subjectMask: CIImage?,
        detailPreservation: Double
    ) -> CIImage? {
        // Compute perceptual luminance -> invert so shadows are bright (high denoise weight).
        let toPerceptual = CIFilter.linearToSRGBToneCurve()
        toPerceptual.inputImage = image

        let shadowSlope = -CGFloat(0.42 * shadowBoost)
        let bias = CGFloat(min(1.0, baseWeight + 0.32 * shadowBoost))
        let lumaVec = CIVector(
            x: 0.2126 * shadowSlope,
            y: 0.7152 * shadowSlope,
            z: 0.0722 * shadowSlope,
            w: 0
        )

        let weightMatrix = CIFilter.colorMatrix()
        weightMatrix.inputImage = toPerceptual.outputImage
        weightMatrix.rVector = lumaVec
        weightMatrix.gVector = lumaVec
        weightMatrix.bVector = lumaVec
        weightMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        weightMatrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

        let clamp = CIFilter.colorClamp()
        clamp.inputImage = weightMatrix.outputImage
        clamp.minComponents = CIVector(x: 0.12, y: 0.12, z: 0.12, w: 0)
        clamp.maxComponents = CIVector(x: 1.0, y: 1.0, z: 1.0, w: 1)

        guard var mask = clamp.outputImage?.cropped(to: extent) else { return nil }

        // Optional subject preservation: attenuate denoise slightly inside subject mask when detail preservation is high.
        if let subjectMask, detailPreservation > 0.45 {
            let preserveFactor = CGFloat((detailPreservation - 0.45) * 0.32)
            let subjectAtten = CIFilter.colorMatrix()
            subjectAtten.inputImage = subjectMask
            subjectAtten.rVector = CIVector(x: -preserveFactor, y: 0, z: 0, w: 0)
            subjectAtten.gVector = CIVector(x: 0, y: -preserveFactor, z: 0, w: 0)
            subjectAtten.bVector = CIVector(x: 0, y: 0, z: -preserveFactor, w: 0)
            subjectAtten.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            subjectAtten.biasVector = CIVector(x: 1.0, y: 1.0, z: 1.0, w: 0)
            if let attenMask = subjectAtten.outputImage?.cropped(to: extent) {
                let mul = CIFilter.multiplyCompositing()
                mul.inputImage = mask
                mul.backgroundImage = attenMask
                if let out = mul.outputImage {
                    mask = out.cropped(to: extent)
                }
            }
        }

        let soft = CIFilter.gaussianBlur()
        soft.inputImage = mask.clampedToExtent()
        soft.radius = 2.0
        return (soft.outputImage ?? mask).cropped(to: extent)
    }

    private func robustMedian(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
