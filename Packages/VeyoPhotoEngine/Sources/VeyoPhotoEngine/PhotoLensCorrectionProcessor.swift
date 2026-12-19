import CoreGraphics
import CoreImage
import Foundation
import Metal
import VeyoMobileCore

/// Uniform parameters passed to the single-pass Metal optical correction kernel.
private struct LensOpticalUniforms {
    var distA: Float
    var distB: Float
    var distC: Float
    var distD: Float
    var autoScale: Float
    var tcaRedScale: Float
    var tcaBlueScale: Float
    var vigK1: Float
    var vigK2: Float
    var vigK3: Float
    var manualVigStrength: Float
    var defringeStrength: Float
    var applyDistortion: UInt32
    var applyCA: UInt32
    var applyVignette: UInt32
    var padding: UInt32
}

/// GPU-accelerated single-pass Metal `CIImageProcessorKernel` for radial lens distortion (PTLens/poly3),
/// lateral chromatic aberration alignment, purple/green edge defringing, and radial vignetting correction.
private final class LensOpticalMetalProcessorKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var cachedPipeline: MTLComputePipelineState?
    private static nonisolated(unsafe) var cachedDeviceID: UInt64 = 0

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct LensOpticalUniforms {
        float distA;
        float distB;
        float distC;
        float distD;
        float autoScale;
        float tcaRedScale;
        float tcaBlueScale;
        float vigK1;
        float vigK2;
        float vigK3;
        float manualVigStrength;
        float defringeStrength;
        uint applyDistortion;
        uint applyCA;
        uint applyVignette;
        uint padding;
    };

    inline float luma709(float3 c) {
        return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
    }

    kernel void lens_optical_correct(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant LensOpticalUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = outTex.get_width();
        uint outH = outTex.get_height();
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);

        float2 size = float2(float(outW), float(outH));
        float2 center = 0.5f * size;
        float halfDiag = max(1.0f, 0.5f * length(size));
        float2 deltaPx = (float2(gid) + 0.5f) - center;
        float r = length(deltaPx) / halfDiag;

        float2 srcDeltaPx = deltaPx;
        if (u.applyDistortion != 0u) {
            float rs = r * u.autoScale;
            float poly = ((u.distA * rs + u.distB) * rs + u.distC) * rs + u.distD;
            srcDeltaPx = deltaPx * u.autoScale * poly;
        }

        float2 baseUV = (srcDeltaPx + center) / size;
        float4 color;

        if (u.applyCA != 0u) {
            float2 rUV = (srcDeltaPx * u.tcaRedScale + center) / size;
            float2 bUV = (srcDeltaPx * u.tcaBlueScale + center) / size;
            float4 sR = inTex.sample(linearSampler, rUV);
            float4 sG = inTex.sample(linearSampler, baseUV);
            float4 sB = inTex.sample(linearSampler, bUV);
            color = float4(sR.r, sG.g, sB.b, sG.a);

            if (u.defringeStrength > 0.001f) {
                float2 texel = 1.0f / size;
                float lL = luma709(inTex.sample(linearSampler, baseUV - float2(texel.x * 1.5f, 0.0f)).rgb);
                float lR = luma709(inTex.sample(linearSampler, baseUV + float2(texel.x * 1.5f, 0.0f)).rgb);
                float lD = luma709(inTex.sample(linearSampler, baseUV - float2(0.0f, texel.y * 1.5f)).rgb);
                float lU = luma709(inTex.sample(linearSampler, baseUV + float2(0.0f, texel.y * 1.5f)).rgb);
                float edgeGrad = max(abs(lR - lL), abs(lU - lD));
                float edgeMask = smoothstep(0.05f, 0.24f, edgeGrad);

                if (edgeMask > 0.001f) {
                    float3 rgb = color.rgb;
                    float lum = luma709(rgb);
                    // Purple/magenta fringe: both R and B clearly above G near high-contrast edges
                    float purpleExcess = max(0.0f, min(rgb.r, rgb.b) - rgb.g);
                    // Green fringe: G clearly above max(R, B) near high-contrast edges
                    float greenExcess = max(0.0f, rgb.g - max(rgb.r, rgb.b));

                    float purpleWeight = clamp(purpleExcess * 5.0f, 0.0f, 1.0f) * edgeMask * u.defringeStrength;
                    float greenWeight = clamp(greenExcess * 4.5f, 0.0f, 1.0f) * edgeMask * u.defringeStrength * 0.85f;
                    float desat = clamp(max(purpleWeight, greenWeight), 0.0f, 0.92f);
                    color.rgb = mix(rgb, float3(lum), desat);
                }
            }
        } else {
            color = inTex.sample(linearSampler, baseUV);
        }

        if (u.applyVignette != 0u) {
            float r2 = r * r;
            float r4 = r2 * r2;
            float r6 = r4 * r2;
            float profileDenom = max(0.35f, 1.0f + u.vigK1 * r2 + u.vigK2 * r4 + u.vigK3 * r6);
            float profileGain = 1.0f / profileDenom;
            float manualGain = exp2(u.manualVigStrength * r2);
            float totalGain = clamp(profileGain * manualGain, 0.25f, 3.0f);
            color.rgb *= totalGain;
        }

        outTex.write(color, gid);
    }
    """

    private static func pipeline(for device: MTLDevice) throws -> MTLComputePipelineState {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedPipeline, cachedDeviceID == device.registryID {
            return cached
        }
        let library = try device.makeLibrary(source: metalSource, options: nil)
        guard let function = library.makeFunction(name: "lens_optical_correct") else {
            throw PhotoEngineError.renderFailed
        }
        let state = try device.makeComputePipelineState(function: function)
        cachedPipeline = state
        cachedDeviceID = device.registryID
        return state
    }

    override class var outputFormat: CIFormat { .RGBAh }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class var synchronizeInputs: Bool { false }

    override class func roi(
        forInput input: Int32,
        arguments: [String: Any]?,
        outputRect: CGRect
    ) -> CGRect {
        if let fullExtent = arguments?["extent"] as? CGRect {
            return fullExtent
        }
        return outputRect
    }

    override class func process(
        with inputs: [any CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: any CIImageProcessorOutput
    ) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let uniformsData = arguments?["uniforms"] as? Data,
              uniformsData.count == MemoryLayout<LensOpticalUniforms>.stride else {
            return
        }

        let pipelineState = try pipeline(for: cmdBuf.device)
        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        uniformsData.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                encoder.setBytes(base, length: MemoryLayout<LensOpticalUniforms>.stride, index: 0)
            }
        }

        let threadsPerGroup = MTLSize(width: 16, height: 16, depth: 1)
        let threadsPerGrid = MTLSize(width: outTex.width, height: outTex.height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }
}

/// Applies optical lens distortion, radial vignetting, and chromatic aberration / defringe
/// corrections on the GPU inside `PhotoEngine`'s CoreImage + Metal pipeline.
final class PhotoLensCorrectionProcessor: @unchecked Sendable {
    func apply(
        to inputImage: CIImage,
        settings: PhotoLensCorrectionSettings,
        metadata: PhotoLensMetadata
    ) -> CIImage {
        guard !settings.isDefault else { return inputImage }
        let extent = inputImage.extent
        guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
            return inputImage
        }

        let resolved = PhotoLensProfileDatabase.resolve(
            metadata: metadata,
            selectedProfileID: settings.selectedProfileID
        )

        // Avoid double-correcting distortion/vignetting when Apple CIRAWFilter already applied
        // the camera's embedded official RAW lens profile in Auto mode.
        let applyProfileDistortionAndVig = settings.isProfileCorrectionEnabled
            && !resolved.usesEmbeddedRAWProfile
            && resolved.profile != nil

        let coeff = resolved.coefficients
        let profA = applyProfileDistortionAndVig ? coeff.distortionA : 0.0
        let profB = applyProfileDistortionAndVig ? coeff.distortionB : 0.0
        let profC = applyProfileDistortionAndVig ? coeff.distortionC : 0.0

        // Manual distortion slider: +100 corrects strong barrel distortion, -100 corrects pincushion.
        let manualB = -(settings.distortionAmount / 100.0) * 0.14
        let totalA = profA
        let totalB = profB + manualB
        let totalC = profC
        let totalD = 1.0 - totalA - totalB - totalC

        let hasDistortion = abs(totalA) > 1e-5 || abs(totalB) > 1e-5 || abs(totalC) > 1e-5
        let autoScale = hasDistortion
            ? computeAutoFillScale(a: totalA, b: totalB, c: totalC, d: totalD, width: extent.width, height: extent.height)
            : 1.0

        let applyCA = settings.removeChromaticAberration
        let tcaR: Double
        let tcaB: Double
        if applyCA {
            if !resolved.usesEmbeddedRAWProfile, resolved.profile != nil {
                tcaR = coeff.tcaRedScale
                tcaB = coeff.tcaBlueScale
            } else {
                // Mild universal lateral CA nudge + edge defringe when RAW already ran embedded correction
                tcaR = resolved.usesEmbeddedRAWProfile ? 1.0 : 1.00035
                tcaB = resolved.usesEmbeddedRAWProfile ? 1.0 : 0.99972
            }
        } else {
            tcaR = 1.0
            tcaB = 1.0
        }

        let vigK1 = applyProfileDistortionAndVig ? coeff.vignetteK1 : 0.0
        let vigK2 = applyProfileDistortionAndVig ? coeff.vignetteK2 : 0.0
        let vigK3 = applyProfileDistortionAndVig ? coeff.vignetteK3 : 0.0
        // Manual vignetting: +100 lifts corners by +1.25 EV, -100 darkens corners by -1.25 EV
        let manualVigEV = (settings.vignetteAmount / 100.0) * 1.25
        let hasVignette = abs(vigK1) > 1e-5 || abs(vigK2) > 1e-5 || abs(vigK3) > 1e-5 || abs(manualVigEV) > 1e-4

        guard hasDistortion || applyCA || hasVignette else {
            return inputImage
        }

        var uniforms = LensOpticalUniforms(
            distA: Float(totalA),
            distB: Float(totalB),
            distC: Float(totalC),
            distD: Float(totalD),
            autoScale: Float(autoScale),
            tcaRedScale: Float(tcaR),
            tcaBlueScale: Float(tcaB),
            vigK1: Float(vigK1),
            vigK2: Float(vigK2),
            vigK3: Float(vigK3),
            manualVigStrength: Float(manualVigEV),
            defringeStrength: Float(applyCA ? (settings.defringeStrength / 100.0) : 0.0),
            applyDistortion: hasDistortion ? 1 : 0,
            applyCA: applyCA ? 1 : 0,
            applyVignette: hasVignette ? 1 : 0,
            padding: 0
        )

        let uniformsData = withUnsafeBytes(of: &uniforms) { Data($0) }
        let args: [String: Any] = [
            "extent": extent,
            "uniforms": uniformsData
        ]

        if let processed = try? LensOpticalMetalProcessorKernel.apply(
            withExtent: extent,
            inputs: [inputImage],
            arguments: args
        ) {
            return processed.cropped(to: extent)
        }
        return inputImage
    }

    /// Computes a minimal zoom-in scale (`<= 1.0`) so distortion correction never reveals black borders.
    private func computeAutoFillScale(
        a: Double,
        b: Double,
        c: Double,
        d: Double,
        width: CGFloat,
        height: CGFloat
    ) -> Double {
        let halfW = Double(width) * 0.5
        let halfH = Double(height) * 0.5
        let halfDiag = max(1.0, hypot(halfW, halfH))

        func evalGain(dx: Double, dy: Double) -> Double {
            let r = hypot(dx, dy) / halfDiag
            return ((a * r + b) * r + c) * r + d
        }

        // Check corners and edge midpoints; any gain > 1.0 would sample outside the image bounds.
        let samplePoints: [(Double, Double)] = [
            (halfW, halfH),
            (halfW, 0),
            (0, halfH)
        ]
        var maxGain = 1.0
        for (dx, dy) in samplePoints {
            let g = evalGain(dx: dx, dy: dy)
            if g > maxGain {
                maxGain = g
            }
        }
        if maxGain <= 1.0005 {
            return 1.0
        }
        return max(0.75, 1.0 / maxGain)
    }
}
