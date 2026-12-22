import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import VeyoMobileCore
import Vision

private struct LiquifyMetalUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var inputOrigin: SIMD2<Float>
    var inputSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
}

/// GPU-accelerated single-pass Metal `CIImageProcessorKernel` that warps an input image
/// using a pre-composed 2D normalized source-UV lookup field (`RG32Float`).
/// Handles arbitrary CoreImage sub-region tiles and Metal texture-pool padding with exact 1:1 coordinate fidelity.
private final class LiquifyMetalProcessorKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var cachedPipeline: MTLComputePipelineState?
    private static nonisolated(unsafe) var cachedDeviceID: UInt64 = 0

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct LiquifyMetalUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 inputOrigin;
        float2 inputSize;
        float2 outputOrigin;
        float2 outputSize;
    };

    kernel void liquify_warp(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::sample> fieldTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        constant LiquifyMetalUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = min(outTex.get_width(), uint(ceil(u.outputSize.x)));
        uint outH = min(outTex.get_height(), uint(ceil(u.outputSize.y)));
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        // Metal textures backing CIImageProcessorInput/Output have row 0 at CoreImage maxY.
        float px = u.outputOrigin.x + float(gid.x) + 0.5f;
        float py = u.outputOrigin.y + u.outputSize.y - float(gid.y) - 0.5f;
        if (px < u.fullOrigin.x || px >= u.fullOrigin.x + u.fullSize.x ||
            py < u.fullOrigin.y || py >= u.fullOrigin.y + u.fullSize.y) {
            outTex.write(float4(0.0f), gid);
            return;
        }

        constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);

        // Top-left Y-down normalized UV in full image space (matching fieldTex & SwiftUI/Vision).
        float2 fullUV = float2(
            (px - u.fullOrigin.x) / max(1.0f, u.fullSize.x),
            (u.fullOrigin.y + u.fullSize.y - py) / max(1.0f, u.fullSize.y)
        );
        fullUV = clamp(fullUV, float2(0.0f), float2(1.0f));

        float2 srcUV = fieldTex.sample(linearSampler, fullUV).rg;
        srcUV = clamp(srcUV, float2(0.0f), float2(1.0f));

        // Map top-left normalized srcUV back to CoreImage coordinates, then into inTex local pixels.
        float srcCIX = u.fullOrigin.x + srcUV.x * u.fullSize.x;
        float srcCIY = u.fullOrigin.y + (1.0f - srcUV.y) * u.fullSize.y;
        float inLocalX = clamp(srcCIX - u.inputOrigin.x, 0.5f, max(0.5f, u.inputSize.x - 0.5f));
        float inLocalY = clamp(u.inputOrigin.y + u.inputSize.y - srcCIY, 0.5f, max(0.5f, u.inputSize.y - 0.5f));

        float2 inTexDims = float2(float(inTex.get_width()), float(inTex.get_height()));
        float2 inTexCoord = float2(
            inLocalX / max(1.0f, inTexDims.x),
            inLocalY / max(1.0f, inTexDims.y)
        );

        float4 color = inTex.sample(linearSampler, inTexCoord);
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
        guard let function = library.makeFunction(name: "liquify_warp") else {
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
        if let fullExtentVec = arguments?["fullExtent"] as? CIVector {
            return fullExtentVec.cgRectValue
        }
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
              let fieldData = arguments?["fieldData"] as? Data,
              let gridW = arguments?["gridW"] as? Int,
              let gridH = arguments?["gridH"] as? Int,
              gridW >= 2, gridH >= 2,
              fieldData.count == gridW * gridH * 2 * MemoryLayout<Float>.size else {
            return
        }

        let fullRect: CGRect
        if let vec = arguments?["fullExtent"] as? CIVector {
            fullRect = vec.cgRectValue
        } else if let rect = arguments?["extent"] as? CGRect {
            fullRect = rect
        } else {
            fullRect = output.region
        }

        let device = cmdBuf.device
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg32Float,
            width: gridW,
            height: gridH,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let fieldTex = device.makeTexture(descriptor: desc) else { return }

        let bytesPerRow = gridW * 2 * MemoryLayout<Float>.size
        fieldData.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                fieldTex.replace(
                    region: MTLRegionMake2D(0, 0, gridW, gridH),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
            }
        }

        var uniforms = LiquifyMetalUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            inputOrigin: SIMD2<Float>(Float(input.region.origin.x), Float(input.region.origin.y)),
            inputSize: SIMD2<Float>(Float(max(1.0, input.region.width)), Float(max(1.0, input.region.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height)))
        )

        let pipelineState = try pipeline(for: device)
        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(fieldTex, index: 1)
        encoder.setTexture(outTex, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<LiquifyMetalUniforms>.stride, index: 0)

        let dispatchW = max(1, min(outTex.width, Int(ceil(output.region.width))))
        let dispatchH = max(1, min(outTex.height, Int(ceil(output.region.height))))
        let threadsPerGroup = MTLSize(width: 16, height: 16, depth: 1)
        let threadsPerGrid = MTLSize(width: dispatchW, height: dispatchH, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }
}

/// Non-destructive GPU Liquify engine.
/// Composes manual brush strokes (Push, Pinch, Bloat, Restore) into a smooth 2D inverse UV warp field
/// and executes a single-pass Metal compute warp inside `PhotoEngine`'s CoreImage pipeline.
public final class PhotoLiquifyProcessor: @unchecked Sendable {
    private let gridSize: Int

    public init(gridSize: Int = 224) {
        self.gridSize = max(64, min(gridSize, 512))
    }

    /// Choose a high-enough UV warp grid resolution so even small faces in wide group photos
    /// receive crisp, undamped sub-feature warps (eyes, nose wings, jawline) matching macOS 1:1.
    private func resolvedGridSize(for settings: PhotoLiquifySettings) -> Int {
        var effective = gridSize
        let activeFaces = settings.faceAdjustments.filter { !$0.isDefault }
        if !activeFaces.isEmpty {
            let minFaceDim = activeFaces.map { min($0.boxWidth, $0.boxHeight) }.min() ?? 0.25
            if minFaceDim < 0.12 {
                effective = max(effective, 512)
            } else if minFaceDim < 0.22 {
                effective = max(effective, 384)
            } else {
                effective = max(effective, 320)
            }
        }
        return max(64, min(effective, 512))
    }

    public func apply(
        to inputImage: CIImage,
        settings: PhotoLiquifySettings,
        personMask: [Float]? = nil
    ) -> CIImage {
        guard !settings.isDefault else { return inputImage }
        let extent = inputImage.extent
        guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
            return inputImage
        }

        let effectiveGridSize = resolvedGridSize(for: settings)
        let needsPersonMask = settings.protectBackground || settings.bodyAdjustments.contains { $0.hasLegs && $0.elongateLegs > 0.01 }
        let resolvedMask: [Float]?
        if needsPersonMask {
            if let provided = personMask, provided.count == effectiveGridSize * effectiveGridSize {
                resolvedMask = provided
            } else {
                resolvedMask = PhotoLiquifyPersonMaskGenerator().generateMask(from: inputImage, gridSize: effectiveGridSize)
            }
        } else {
            resolvedMask = nil
        }

        let aspect = Double(extent.width / extent.height)
        let (fieldData, gridW, gridH) = buildWarpField(
            settings: settings,
            aspectRatio: aspect,
            personMask: resolvedMask,
            gridSize: effectiveGridSize
        )

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
            "fieldData": fieldData,
            "gridW": gridW,
            "gridH": gridH
        ]

        if let processed = try? LiquifyMetalProcessorKernel.apply(
            withExtent: extent,
            inputs: [inputImage],
            arguments: args
        ) {
            return processed.cropped(to: extent)
        }
        return inputImage
    }

    // MARK: - Inverse UV Warp Field Composition

    private func buildWarpField(
        settings: PhotoLiquifySettings,
        aspectRatio: Double,
        personMask: [Float]?,
        gridSize effectiveGridSize: Int
    ) -> (Data, Int, Int) {
        let gW = effectiveGridSize
        let gH = effectiveGridSize
        let count = gW * gH

        // Aspect scaling so brush circles are geometrically round in pixel space
        let scaleX = aspectRatio >= 1.0 ? aspectRatio : 1.0
        let scaleY = aspectRatio >= 1.0 ? 1.0 : (1.0 / max(0.01, aspectRatio))

        // Interleaved RG32Float array storing (srcU, srcV) in Metal top-left Y-down normalized UV [0, 1]
        var field = [Float](repeating: 0, count: count * 2)
        for y in 0..<gH {
            let v = (Float(y) + 0.5) / Float(gH)
            let rowBase = y * gW * 2
            for x in 0..<gW {
                let u = (Float(x) + 0.5) / Float(gW)
                field[rowBase + x * 2] = u
                field[rowBase + x * 2 + 1] = v
            }
        }

        var scratch = field

        // 1. Apply AI Auto Face Liquify adjustments (aesthetically calibrated landmark-guided warps)
        for face in settings.faceAdjustments where !face.isDefault {
            applyAutoFaceAdjustment(
                face,
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 2. Apply AI Auto Body local warps (Small Head, Slim Waist, Slim Legs)
        for body in settings.bodyAdjustments where !body.isDefault {
            applyAutoBodyLocalAdjustment(
                body,
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 3. Compose manual brush strokes cleanly on top
        for stroke in settings.strokes {
            guard !stroke.points.isEmpty else { continue }
            let radius = max(0.015, stroke.radius)
            let strength = min(max(stroke.strength, 0.05), 1.0)

            switch stroke.tool {
            case .push:
                guard stroke.points.count >= 2 else { continue }
                for i in 1..<stroke.points.count {
                    let p0 = stroke.points[i - 1]
                    let p1 = stroke.points[i]
                    // Both SwiftUI and CIImageProcessorKernel's Metal textures use top-left Y-down UV [0, 1]
                    let u0 = p0.x
                    let v0 = p0.y
                    let u1 = p1.x
                    let v1 = p1.y

                    let du = u1 - u0
                    let dv = v1 - v0
                    let stepDist = hypot(du * scaleX, dv * scaleY)
                    guard stepDist > 1e-5 else { continue }

                    // Subdivide long fast swipes into smooth overlapping stamps
                    let maxStep = max(0.006, radius * 0.22)
                    let subSteps = max(1, min(24, Int(ceil(stepDist / maxStep))))
                    let subDu = du / Double(subSteps)
                    let subDv = dv / Double(subSteps)

                    for s in 0..<subSteps {
                        let cu = u0 + subDu * (Double(s) + 0.5)
                        let cv = v0 + subDv * (Double(s) + 0.5)
                        applyPushStamp(
                            field: &field,
                            scratch: &scratch,
                            gW: gW,
                            gH: gH,
                            centerU: cu,
                            centerV: cv,
                            deltaU: subDu,
                            deltaV: subDv,
                            radius: radius,
                            strength: strength,
                            scaleX: scaleX,
                            scaleY: scaleY
                        )
                    }
                }

            case .pinch, .bloat:
                let isPinch = stroke.tool == .pinch
                // Subsample dense drag trails so pinch/bloat builds smoothly without over-folding
                var lastU: Double?
                var lastV: Double?
                let spacing = max(0.012, radius * 0.35)
                for pt in stroke.points {
                    let cu = pt.x
                    let cv = pt.y
                    if let lu = lastU, let lv = lastV {
                        if hypot((cu - lu) * scaleX, (cv - lv) * scaleY) < spacing {
                            continue
                        }
                    }
                    lastU = cu
                    lastV = cv
                    applyRadialStamp(
                        field: &field,
                        scratch: &scratch,
                        gW: gW,
                        gH: gH,
                        centerU: cu,
                        centerV: cv,
                        radius: radius,
                        strength: strength,
                        isPinch: isPinch,
                        scaleX: scaleX,
                        scaleY: scaleY
                    )
                }

            case .restore:
                for pt in stroke.points {
                    applyRestoreStamp(
                        field: &field,
                        gW: gW,
                        gH: gH,
                        centerU: pt.x,
                        centerV: pt.y,
                        radius: radius,
                        strength: strength,
                        scaleX: scaleX,
                        scaleY: scaleY
                    )
                }
            }
        }

        // 4. Phase 3 Background Straight-Line Protection: dampen local displacements outside soft person mask
        if settings.protectBackground, let mask = personMask, mask.count == count {
            for y in 0..<gH {
                let v = (Float(y) + 0.5) / Float(gH)
                let rowBase = y * gW * 2
                let maskRow = y * gW
                for x in 0..<gW {
                    let u = (Float(x) + 0.5) / Float(gW)
                    let m = min(max(mask[maskRow + x] * 1.15, 0.0), 1.0)
                    let idx = rowBase + x * 2
                    field[idx] = u + (field[idx] - u) * m
                    field[idx + 1] = v + (field[idx + 1] - v) * m
                }
            }
        }

        // 5. Phase 3 Scene-Preserving Leg Elongation (scoped to person column + mask so background stays unstretched)
        for legBody in settings.bodyAdjustments where legBody.hasLegs && legBody.elongateLegs > 0.01 && (legBody.ankleY - legBody.hipY) > 0.08 {
            applyVerticalLegElongation(
                legBody,
                personMask: personMask,
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH
            )
        }

        let data = field.withUnsafeBytes { Data($0) }
        return (data, gW, gH)
    }

    @inline(__always)
    private func sampleFieldBilinear(
        _ field: [Float],
        gW: Int,
        gH: Int,
        u: Double,
        v: Double
    ) -> (Float, Float) {
        let cu = min(max(u, 0.0), 1.0)
        let cv = min(max(v, 0.0), 1.0)
        let fx = cu * Double(gW) - 0.5
        let fy = cv * Double(gH) - 0.5

        let x0 = max(0, min(gW - 1, Int(floor(fx))))
        let y0 = max(0, min(gH - 1, Int(floor(fy))))
        let x1 = min(gW - 1, x0 + 1)
        let y1 = min(gH - 1, y0 + 1)

        let tx = Float(min(max(fx - Double(x0), 0.0), 1.0))
        let ty = Float(min(max(fy - Double(y0), 0.0), 1.0))

        let i00 = (y0 * gW + x0) * 2
        let i10 = (y0 * gW + x1) * 2
        let i01 = (y1 * gW + x0) * 2
        let i11 = (y1 * gW + x1) * 2

        let uTop = field[i00] * (1 - tx) + field[i10] * tx
        let uBot = field[i01] * (1 - tx) + field[i11] * tx
        let vTop = field[i00 + 1] * (1 - tx) + field[i10 + 1] * tx
        let vBot = field[i01 + 1] * (1 - tx) + field[i11 + 1] * tx

        return (uTop * (1 - ty) + uBot * ty, vTop * (1 - ty) + vBot * ty)
    }

    private func applyPushStamp(
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int,
        centerU: Double,
        centerV: Double,
        deltaU: Double,
        deltaV: Double,
        radius: Double,
        strength: Double,
        scaleX: Double,
        scaleY: Double
    ) {
        let rU = radius / scaleX
        let rV = radius / scaleY
        let minX = max(0, Int(floor((centerU - rU) * Double(gW))) - 1)
        let maxX = min(gW - 1, Int(ceil((centerU + rU) * Double(gW))) + 1)
        let minY = max(0, Int(floor((centerV - rV) * Double(gH))) - 1)
        let maxY = min(gH - 1, Int(ceil((centerV + rV) * Double(gH))) + 1)
        guard minX <= maxX, minY <= maxY else { return }

        let invR2 = 1.0 / (radius * radius)
        let gain = 0.85 * strength

        for y in minY...maxY {
            let v = (Double(y) + 0.5) / Double(gH)
            let dy = (v - centerV) * scaleY
            let dy2 = dy * dy
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let u = (Double(x) + 0.5) / Double(gW)
                let dx = (u - centerU) * scaleX
                let r2 = (dx * dx + dy2) * invR2
                let idx = rowBase + x * 2
                if r2 >= 1.0 {
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                    continue
                }
                let t = 1.0 - r2
                let w = t * t * gain
                let prevU = u - deltaU * w
                let prevV = v - deltaV * w
                let (su, sv) = sampleFieldBilinear(field, gW: gW, gH: gH, u: prevU, v: prevV)
                scratch[idx] = su
                scratch[idx + 1] = sv
            }
        }

        for y in minY...maxY {
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let idx = rowBase + x * 2
                field[idx] = scratch[idx]
                field[idx + 1] = scratch[idx + 1]
            }
        }
    }

    private func applyRadialStamp(
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int,
        centerU: Double,
        centerV: Double,
        radius: Double,
        strength: Double,
        isPinch: Bool,
        scaleX: Double,
        scaleY: Double
    ) {
        let rU = radius / scaleX
        let rV = radius / scaleY
        let minX = max(0, Int(floor((centerU - rU) * Double(gW))) - 1)
        let maxX = min(gW - 1, Int(ceil((centerU + rU) * Double(gW))) + 1)
        let minY = max(0, Int(floor((centerV - rV) * Double(gH))) - 1)
        let maxY = min(gH - 1, Int(ceil((centerV + rV) * Double(gH))) + 1)
        guard minX <= maxX, minY <= maxY else { return }

        let invR2 = 1.0 / (radius * radius)
        let amount = (isPinch ? 0.24 : -0.22) * strength

        for y in minY...maxY {
            let v = (Double(y) + 0.5) / Double(gH)
            let offV = v - centerV
            let dy = offV * scaleY
            let dy2 = dy * dy
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let u = (Double(x) + 0.5) / Double(gW)
                let offU = u - centerU
                let dx = offU * scaleX
                let r2 = (dx * dx + dy2) * invR2
                let idx = rowBase + x * 2
                if r2 >= 1.0 {
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                    continue
                }
                let t = 1.0 - r2
                let w = t * t * amount
                let prevU = u + offU * w
                let prevV = v + offV * w
                let (su, sv) = sampleFieldBilinear(field, gW: gW, gH: gH, u: prevU, v: prevV)
                scratch[idx] = su
                scratch[idx + 1] = sv
            }
        }

        for y in minY...maxY {
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let idx = rowBase + x * 2
                field[idx] = scratch[idx]
                field[idx + 1] = scratch[idx + 1]
            }
        }
    }

    private func applyRestoreStamp(
        field: inout [Float],
        gW: Int,
        gH: Int,
        centerU: Double,
        centerV: Double,
        radius: Double,
        strength: Double,
        scaleX: Double,
        scaleY: Double
    ) {
        let rU = radius / scaleX
        let rV = radius / scaleY
        let minX = max(0, Int(floor((centerU - rU) * Double(gW))) - 1)
        let maxX = min(gW - 1, Int(ceil((centerU + rU) * Double(gW))) + 1)
        let minY = max(0, Int(floor((centerV - rV) * Double(gH))) - 1)
        let maxY = min(gH - 1, Int(ceil((centerV + rV) * Double(gH))) + 1)
        guard minX <= maxX, minY <= maxY else { return }

        let invR2 = 1.0 / (radius * radius)
        let rate = min(1.0, strength * 0.65)

        for y in minY...maxY {
            let v = (Double(y) + 0.5) / Double(gH)
            let dy = (v - centerV) * scaleY
            let dy2 = dy * dy
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let u = (Double(x) + 0.5) / Double(gW)
                let dx = (u - centerU) * scaleX
                let r2 = (dx * dx + dy2) * invR2
                if r2 >= 1.0 { continue }
                let t = 1.0 - r2
                let alpha = Float(t * t * rate)
                let idx = rowBase + x * 2
                field[idx] = field[idx] * (1 - alpha) + Float(u) * alpha
                field[idx + 1] = field[idx + 1] * (1 - alpha) + Float(v) * alpha
            }
        }
    }

    // MARK: - AI Auto Face Liquify Warp Synthesis

    /// Perceptual aesthetic response curve (`0...100` -> `0...1`):
    /// Gives fine, immediately visible response in the `10...45` natural retouching sweet spot
    /// while capping the upper range cleanly so even `80...100` remains anatomically plausible.
    @inline(__always)
    private func aestheticCurve(_ sliderValue: Double) -> Double {
        let t = min(max(sliderValue / 100.0, 0.0), 1.0)
        guard t > 0 else { return 0 }
        return pow(t, 0.78)
    }

    private func applyAutoFaceAdjustment(
        _ face: PhotoLiquifyFaceAdjustment,
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int,
        scaleX: Double,
        scaleY: Double
    ) {
        let cU = face.faceCenter.x
        let cV = face.faceCenter.y
        let fR = max(0.015, face.faceRadius)

        // 1. Small Face (head-to-shoulder proportion refinement, visible from slider 10+ yet clean at 100)
        if face.smallFace > 0.01 {
            let curve = aestheticCurve(face.smallFace)
            applyRadialStamp(
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                centerU: cU,
                centerV: cV,
                radius: fR * 1.20,
                strength: curve * 0.56,
                isPinch: true,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 2. Slim Face (anatomical lower-cheek & masseter contour inward, preserving cheekbones/ears)
        if face.slimFace > 0.01 {
            let curve = aestheticCurve(face.slimFace)
            let cheekRadius = max(0.012, fR * 0.62)
            let midRadius = max(0.010, fR * 0.52)
            let pairs: [(PhotoLiquifyPoint, PhotoLiquifyPoint)] = [
                (face.leftCheek, face.leftJaw),
                (face.rightCheek, face.rightJaw)
            ]
            for (cheek, jaw) in pairs {
                let ku = cheek.x
                let kv = cheek.y
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: ku,
                    centerV: kv,
                    deltaU: (cU - ku) * 0.21 * curve,
                    deltaV: (cV - kv) * 0.21 * curve * 0.20,
                    radius: cheekRadius,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
                // Smooth masseter transition point midway between cheek and jaw
                let mu = (cheek.x + jaw.x) * 0.5
                let mv = (cheek.y + jaw.y) * 0.5
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: mu,
                    centerV: mv,
                    deltaU: (cU - mu) * 0.135 * curve,
                    deltaV: (cV - mv) * 0.135 * curve * 0.18,
                    radius: midRadius,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }

        // 3. Jawline / V-Chin (refined jaw-angle taper + gentle chin lift without sharp cone chin)
        if face.jawline > 0.01 {
            let curve = aestheticCurve(face.jawline)
            let jawRadius = max(0.011, fR * 0.54)
            let pullFactor = 0.195 * curve
            for jaw in [face.leftJaw, face.rightJaw] {
                let ju = jaw.x
                let jv = jaw.y
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: ju,
                    centerV: jv,
                    deltaU: (cU - ju) * pullFactor,
                    deltaV: (cV - jv) * pullFactor * 0.22,
                    radius: jawRadius,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
            let chU = face.chin.x
            let chV = face.chin.y
            applyPushStamp(
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                centerU: chU,
                centerV: chV,
                deltaU: (cU - chU) * 0.062 * curve,
                deltaV: (cV - chV) * 0.075 * curve,
                radius: max(0.010, fR * 0.44),
                strength: 1.0,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 4. Enlarge Eyes (clearly visible brightening from 10+, anatomically smooth up to 100)
        if face.eyeEnlarge > 0.01 {
            let curve = aestheticCurve(face.eyeEnlarge)
            let eR = max(0.009, face.eyeRadius * 1.48)
            for eye in [face.leftEye, face.rightEye] {
                applyRadialStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: eye.x,
                    centerV: eye.y,
                    radius: eR,
                    strength: curve * 0.86,
                    isPinch: false,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }

        // 5. Slim Nose (tight alar-wing inward refinement preserving lip & cheek contours)
        if face.slimNose > 0.01 {
            let curve = aestheticCurve(face.slimNose)
            let nCenterU = face.noseCenter.x
            let nCenterV = face.noseCenter.y
            let nR = max(0.009, fR * 0.24)
            let pull = 0.26 * curve
            for wing in [face.leftNose, face.rightNose] {
                let wu = wing.x
                let wv = wing.y
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: wu,
                    centerV: wv,
                    deltaU: (nCenterU - wu) * pull,
                    deltaV: (nCenterV - wv) * pull * 0.12,
                    radius: nR,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }
    }

    // MARK: - Phase 3: AI Auto Body Liquify Warp Synthesis

    private func applyAutoBodyLocalAdjustment(
        _ body: PhotoLiquifyBodyAdjustment,
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int,
        scaleX: Double,
        scaleY: Double
    ) {
        // 1. Small Head (flat-top uniform head+hair scale shrink for clear, natural head-to-body ratio)
        if body.smallHead > 0.01 {
            let curve = aestheticCurve(body.smallHead)
            applyHeadScaleShrink(
                centerU: body.headCenter.x,
                centerV: body.headCenter.y,
                radius: max(0.032, body.headRadius * 1.75),
                amount: 0.145 * curve,
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 2. Slim Waist (smooth horizontal pull on left & right waist edges toward torso axis)
        if body.slimWaist > 0.01 {
            let curve = aestheticCurve(body.slimWaist)
            let waistRadius = max(0.024, body.torsoWidth * 0.62)
            let pull = 0.115 * curve
            let axisX = body.torsoCenter.x
            for waistPt in [body.leftWaist, body.rightWaist] {
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: waistPt.x,
                    centerV: waistPt.y,
                    deltaU: (axisX - waistPt.x) * pull,
                    deltaV: (body.torsoCenter.y - waistPt.y) * pull * 0.08,
                    radius: waistRadius,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }

        // 3. Slim Legs (bone-aligned perpendicular capsule slimming along hip->knee and knee->ankle)
        // Works smoothly across standing, seated, crossed, and 45-degree angled poses with zero circular dents.
        if body.hasLegs && body.slimLegs > 0.01 {
            let curve = aestheticCurve(body.slimLegs)
            let thighRadius = max(0.022, body.legRadius * 1.35)
            let calfRadius = max(0.018, body.legRadius * 1.10)
            let thighAmount = 0.145 * curve
            let calfAmount = 0.125 * curve

            if let lHip = body.leftHip, let lKnee = body.leftKnee {
                applyBoneSegmentSlim(
                    from: lHip,
                    to: lKnee,
                    radius: thighRadius,
                    amount: thighAmount,
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
            if let rHip = body.rightHip, let rKnee = body.rightKnee {
                applyBoneSegmentSlim(
                    from: rHip,
                    to: rKnee,
                    radius: thighRadius,
                    amount: thighAmount,
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
            if let lKnee = body.leftKnee, let lAnkle = body.leftAnkle {
                applyBoneSegmentSlim(
                    from: lKnee,
                    to: lAnkle,
                    radius: calfRadius,
                    amount: calfAmount,
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
            if let rKnee = body.rightKnee, let rAnkle = body.rightAnkle {
                applyBoneSegmentSlim(
                    from: rKnee,
                    to: rAnkle,
                    radius: calfRadius,
                    amount: calfAmount,
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }
    }

    /// Slims pixels strictly perpendicular to a 2D anatomical bone segment (`a -> b`),
    /// tapering smoothly to 0 at both joint endpoints (`sin(pi * s)`) so knees, hips, and ankles never kink.
    private func applyBoneSegmentSlim(
        from a: PhotoLiquifyPoint,
        to b: PhotoLiquifyPoint,
        radius: Double,
        amount: Double,
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int,
        scaleX: Double,
        scaleY: Double
    ) {
        let abX = (b.x - a.x) * scaleX
        let abY = (b.y - a.y) * scaleY
        let segLen = hypot(abX, abY)
        guard segLen > 0.035, radius > 0.005, amount > 1e-4 else { return }

        // Unit tangent T along the bone and unit normal N perpendicular to the bone (in aspect-corrected space)
        let tx = abX / segLen
        let ty = abY / segLen
        let nx = -ty
        let ny = tx

        let rU = radius / scaleX
        let rV = radius / scaleY
        let minU = min(a.x, b.x) - rU
        let maxU = max(a.x, b.x) + rU
        let minV = min(a.y, b.y) - rV
        let maxV = max(a.y, b.y) + rV

        let minX = max(0, Int(floor(minU * Double(gW))) - 1)
        let maxX = min(gW - 1, Int(ceil(maxU * Double(gW))) + 1)
        let minY = max(0, Int(floor(minV * Double(gH))) - 1)
        let maxY = min(gH - 1, Int(ceil(maxV * Double(gH))) + 1)
        guard minX <= maxX, minY <= maxY else { return }

        let invR = 1.0 / radius

        for y in minY...maxY {
            let v = (Double(y) + 0.5) / Double(gH)
            let pY = (v - a.y) * scaleY
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let u = (Double(x) + 0.5) / Double(gW)
                let pX = (u - a.x) * scaleX
                let idx = rowBase + x * 2

                // Longitudinal projection along the bone [0, 1]
                let s = (pX * tx + pY * ty) / segLen
                if s <= 0.0 || s >= 1.0 {
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                    continue
                }

                // Signed perpendicular distance from the bone axis
                let d = pX * nx + pY * ny
                let normD = abs(d) * invR
                if normD >= 1.0 {
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                    continue
                }

                // Smooth longitudinal taper + smooth radial bell (zero seam, zero pinch crease)
                let alongWeight = sin(Double.pi * s)
                let radialT = 1.0 - normD * normD
                let w = radialT * radialT * alongWeight * amount

                // Inverse UV mapping: sample slightly farther out along N so the leg narrows inward toward the bone
                let shiftU = (d * nx * w) / scaleX
                let shiftV = (d * ny * w) / scaleY
                let (su, sv) = sampleFieldBilinear(field, gW: gW, gH: gH, u: u + shiftU, v: v + shiftV)
                scratch[idx] = su
                scratch[idx + 1] = sv
            }
        }

        for y in minY...maxY {
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let idx = rowBase + x * 2
                field[idx] = scratch[idx]
                field[idx + 1] = scratch[idx + 1]
            }
        }
    }

    /// Flat-top uniform head-scale shrink for `小头` (Head-to-Body Ratio).
    /// Scales the entire head + hair + face uniformly inside the core (`r <= 0.45`) with zero fish-eye nose pinch,
    /// then smoothly blends back to 1:1 across the neck/shoulders (`0.45 < r < 1.0`).
    private func applyHeadScaleShrink(
        centerU: Double,
        centerV: Double,
        radius: Double,
        amount: Double,
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int,
        scaleX: Double,
        scaleY: Double
    ) {
        let rU = radius / scaleX
        let rV = radius / scaleY
        let minX = max(0, Int(floor((centerU - rU) * Double(gW))) - 1)
        let maxX = min(gW - 1, Int(ceil((centerU + rU) * Double(gW))) + 1)
        let minY = max(0, Int(floor((centerV - rV) * Double(gH))) - 1)
        let maxY = min(gH - 1, Int(ceil((centerV + rV) * Double(gH))) + 1)
        guard minX <= maxX, minY <= maxY else { return }

        let invR = 1.0 / radius
        let coreEnd = 0.45

        for y in minY...maxY {
            let v = (Double(y) + 0.5) / Double(gH)
            let offV = v - centerV
            let dy = offV * scaleY
            let dy2 = dy * dy
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let u = (Double(x) + 0.5) / Double(gW)
                let offU = u - centerU
                let dx = offU * scaleX
                let r = sqrt(dx * dx + dy2) * invR
                let idx = rowBase + x * 2
                if r >= 1.0 {
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                    continue
                }
                let env: Double
                if r <= coreEnd {
                    env = 1.0
                } else {
                    let t = (1.0 - r) / (1.0 - coreEnd)
                    env = t * t * (3.0 - 2.0 * t)
                }
                let scaleDelta = amount * env
                let prevU = centerU + offU * (1.0 + scaleDelta)
                let prevV = centerV + offV * (1.0 + scaleDelta)
                let (su, sv) = sampleFieldBilinear(field, gW: gW, gH: gH, u: prevU, v: prevV)
                scratch[idx] = su
                scratch[idx + 1] = sv
            }
        }

        for y in minY...maxY {
            let rowBase = y * gW * 2
            for x in minX...maxX {
                let idx = rowBase + x * 2
                field[idx] = scratch[idx]
                field[idx + 1] = scratch[idx + 1]
            }
        }
    }

    /// Scene-preserving monotonic leg elongation across `[yStart, yEnd]`.
    /// Scoped to the person's body column and soft `personMask` so background benches, railings,
    /// trees, and scenery stay 100% unstretched while the person's legs visibly elongate with zero squashing.
    private func applyVerticalLegElongation(
        _ body: PhotoLiquifyBodyAdjustment,
        personMask: [Float]?,
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int
    ) {
        let curve = aestheticCurve(body.elongateLegs)
        guard curve > 0.001 else { return }

        let rawSpan = max(0.08, body.ankleY - body.hipY)
        let yStart = min(max(body.hipY + rawSpan * 0.10, 0.22), 0.85)
        let yEnd = min(0.99, max(yStart + 0.08, body.ankleY + 0.03))
        let span = yEnd - yStart
        guard span > 0.06 else { return }

        // Smooth plateau stretch factor S in [1.0, 1.16] (visibly elongates legs without squashing knees/feet)
        let maxReduction = 1.0 - (1.0 / (1.0 + 0.16 * curve))
        let ramp = 0.16

        // Precompute exact monotonic vertical mapping (d(prevV)/dv <= 1 everywhere)
        var mappedV = [Double](repeating: 0, count: gH)
        let dv = 1.0 / Double(gH)
        var accV = 0.0
        for y in 0..<gH {
            let v = (Double(y) + 0.5) / Double(gH)
            let rate: Double
            if v <= yStart || v >= yEnd {
                rate = 1.0
            } else {
                let u = (v - yStart) / span
                let env: Double
                if u < ramp {
                    let t = u / ramp
                    env = t * t * (3.0 - 2.0 * t)
                } else if u > (1.0 - ramp) {
                    let t = (1.0 - u) / ramp
                    env = t * t * (3.0 - 2.0 * t)
                } else {
                    env = 1.0
                }
                rate = 1.0 - maxReduction * env
            }
            mappedV[y] = min(max(accV + 0.5 * dv * rate, 0.0), 1.0)
            accV += dv * rate
        }

        // Horizontal body-column soft window so distant left/right scenery is never stretched
        let colPad = max(0.04, body.boxWidth * 0.12)
        let colMinX = max(0.0, body.boxX - colPad)
        let colMaxX = min(1.0, body.boxX + body.boxWidth + colPad)
        let hasMask = (personMask != nil && personMask!.count == gW * gH)

        for y in 0..<gH {
            let v = (Double(y) + 0.5) / Double(gH)
            let targetV = mappedV[y]
            let deltaV = targetV - v
            let rowBase = y * gW * 2
            let maskRow = y * gW

            if abs(deltaV) < 1e-6 {
                for x in 0..<gW {
                    let idx = rowBase + x * 2
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                }
                continue
            }

            for x in 0..<gW {
                let u = (Double(x) + 0.5) / Double(gW)
                let idx = rowBase + x * 2

                // Compute smooth horizontal body-column weight
                let colW: Double
                if u <= colMinX || u >= colMaxX {
                    colW = 0.0
                } else if u < body.boxX {
                    let t = (u - colMinX) / max(1e-4, body.boxX - colMinX)
                    colW = t * t * (3.0 - 2.0 * t)
                } else if u > body.boxX + body.boxWidth {
                    let t = (colMaxX - u) / max(1e-4, colMaxX - (body.boxX + body.boxWidth))
                    colW = t * t * (3.0 - 2.0 * t)
                } else {
                    colW = 1.0
                }

                // Combine with soft person segmentation mask so background benches/trees stay 100% original
                let sceneW: Double
                if hasMask, let mask = personMask {
                    let m = Double(min(max(mask[maskRow + x] * 1.25, 0.0), 1.0))
                    sceneW = colW * m
                } else {
                    sceneW = colW
                }

                if sceneW <= 0.001 {
                    scratch[idx] = field[idx]
                    scratch[idx + 1] = field[idx + 1]
                    continue
                }

                let prevV = min(max(v + deltaV * sceneW, 0.0), 1.0)
                let (su, sv) = sampleFieldBilinear(field, gW: gW, gH: gH, u: u, v: prevV)
                scratch[idx] = su
                scratch[idx + 1] = sv
            }
        }
        field = scratch
    }
}

// MARK: - On-Device Vision Face Anchor Detector for Auto Face Liquify

public struct PhotoLiquifyDetectedFace: Identifiable, Sendable {
    public let id: UUID
    public let index: Int
    public let adjustment: PhotoLiquifyFaceAdjustment
    public let avatarJPEGData: Data?

    public init(id: UUID, index: Int, adjustment: PhotoLiquifyFaceAdjustment, avatarJPEGData: Data?) {
        self.id = id
        self.index = index
        self.adjustment = adjustment
        self.avatarJPEGData = avatarJPEGData
    }
}

public struct PhotoLiquifyFaceAnchorDetector: Sendable {
    public init() {}

    /// Detects faces & facial landmarks on-device using Apple Vision (`VNDetectFaceLandmarksRequest`).
    /// Merges with any previously saved `existingAdjustments` by nearest face center so user sliders persist!
    public func detectFaces(
        in cgImage: CGImage,
        existingAdjustments: [PhotoLiquifyFaceAdjustment] = []
    ) -> [PhotoLiquifyDetectedFace] {
        autoreleasepool {
            let width = Double(cgImage.width)
            let height = Double(cgImage.height)
            guard width >= 16, height >= 16 else { return [] }

            let minSide = min(width, height)
            let scaleX = width / minSide
            let scaleY = height / minSide

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let req = VNDetectFaceLandmarksRequest()
            do {
                try handler.perform([req])
            } catch {
                return []
            }

            let observations = (req.results ?? [])
                .filter { $0.boundingBox.width > 0.008 && $0.boundingBox.height > 0.008 }
                .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }
                .prefix(24)

            var usedExistingIDs: Set<UUID> = []
            var results: [PhotoLiquifyDetectedFace] = []

            for (idx, obs) in observations.enumerated() {
                let box = obs.boundingBox
                let boxX = Double(box.minX)
                let boxY = Double(1.0 - box.maxY)
                let boxW = Double(box.width)
                let boxH = Double(box.height)
                let center = PhotoLiquifyPoint(x: boxX + boxW * 0.5, y: boxY + boxH * 0.52)
                let faceRadius = max(boxW * scaleX, boxH * scaleY) * 0.56

                func toDisplayPoint(_ pt: CGPoint) -> PhotoLiquifyPoint {
                    let nx = Double(box.minX + pt.x * box.width)
                    let ny = Double(1.0 - (box.minY + pt.y * box.height))
                    return PhotoLiquifyPoint(x: nx, y: ny)
                }

                func centroid(of region: VNFaceLandmarkRegion2D?) -> PhotoLiquifyPoint? {
                    guard let region, region.pointCount > 0 else { return nil }
                    var sx = 0.0
                    var sy = 0.0
                    for p in region.normalizedPoints {
                        let dp = toDisplayPoint(p)
                        sx += dp.x
                        sy += dp.y
                    }
                    let n = Double(region.pointCount)
                    return PhotoLiquifyPoint(x: sx / n, y: sy / n)
                }

                var leftCheek = PhotoLiquifyPoint(x: boxX + boxW * 0.08, y: boxY + boxH * 0.58)
                var rightCheek = PhotoLiquifyPoint(x: boxX + boxW * 0.92, y: boxY + boxH * 0.58)
                var leftJaw = PhotoLiquifyPoint(x: boxX + boxW * 0.20, y: boxY + boxH * 0.80)
                var rightJaw = PhotoLiquifyPoint(x: boxX + boxW * 0.80, y: boxY + boxH * 0.80)
                var chin = PhotoLiquifyPoint(x: boxX + boxW * 0.50, y: boxY + boxH * 0.96)

                if let contour = obs.landmarks?.faceContour, contour.pointCount >= 9 {
                    let pts = contour.normalizedPoints
                    let n = pts.count
                    leftCheek = toDisplayPoint(pts[Int(Double(n - 1) * 0.20)])
                    leftJaw = toDisplayPoint(pts[Int(Double(n - 1) * 0.34)])
                    chin = toDisplayPoint(pts[n / 2])
                    rightJaw = toDisplayPoint(pts[Int(Double(n - 1) * 0.66)])
                    rightCheek = toDisplayPoint(pts[Int(Double(n - 1) * 0.80)])
                }

                let leftEye = centroid(of: obs.landmarks?.leftEye)
                    ?? PhotoLiquifyPoint(x: boxX + boxW * 0.32, y: boxY + boxH * 0.40)
                let rightEye = centroid(of: obs.landmarks?.rightEye)
                    ?? PhotoLiquifyPoint(x: boxX + boxW * 0.68, y: boxY + boxH * 0.40)
                let eyeDist = hypot((rightEye.x - leftEye.x) * scaleX, (rightEye.y - leftEye.y) * scaleY)
                let eyeRadius = max(0.008, eyeDist * 0.34)

                let noseCenter = centroid(of: obs.landmarks?.nose)
                    ?? PhotoLiquifyPoint(x: boxX + boxW * 0.50, y: boxY + boxH * 0.56)
                let noseHalfW = boxW * 0.14
                let leftNose = PhotoLiquifyPoint(x: noseCenter.x - noseHalfW, y: noseCenter.y + boxH * 0.04)
                let rightNose = PhotoLiquifyPoint(x: noseCenter.x + noseHalfW, y: noseCenter.y + boxH * 0.04)
                let noseRadius = max(0.008, faceRadius * 0.24)

                let matchedExisting = existingAdjustments.first { existing in
                    guard !usedExistingIDs.contains(existing.id) else { return false }
                    let dist = hypot(existing.faceCenter.x - center.x, existing.faceCenter.y - center.y)
                    return dist < max(0.05, max(boxW, boxH) * 0.65)
                }
                if let matchedExisting {
                    usedExistingIDs.insert(matchedExisting.id)
                }

                let adj = PhotoLiquifyFaceAdjustment(
                    id: matchedExisting?.id ?? UUID(),
                    boxX: boxX,
                    boxY: boxY,
                    boxWidth: boxW,
                    boxHeight: boxH,
                    faceCenter: center,
                    faceRadius: faceRadius,
                    leftCheek: leftCheek,
                    rightCheek: rightCheek,
                    leftJaw: leftJaw,
                    rightJaw: rightJaw,
                    chin: chin,
                    leftEye: leftEye,
                    rightEye: rightEye,
                    eyeRadius: eyeRadius,
                    leftNose: leftNose,
                    rightNose: rightNose,
                    noseCenter: noseCenter,
                    noseRadius: noseRadius,
                    slimFace: matchedExisting?.slimFace ?? 0,
                    jawline: matchedExisting?.jawline ?? 0,
                    eyeEnlarge: matchedExisting?.eyeEnlarge ?? 0,
                    slimNose: matchedExisting?.slimNose ?? 0,
                    smallFace: matchedExisting?.smallFace ?? 0
                )

                let avatar = makeFaceAvatarJPEG(from: cgImage, visionBox: box, maxSide: 120)
                results.append(PhotoLiquifyDetectedFace(
                    id: adj.id,
                    index: idx + 1,
                    adjustment: adj,
                    avatarJPEGData: avatar
                ))
            }

            return results
        }
    }

    private func makeFaceAvatarJPEG(from cgImage: CGImage, visionBox: CGRect, maxSide: Int) -> Data? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let pxRect = CGRect(
            x: visionBox.minX * w,
            y: (1.0 - visionBox.maxY) * h,
            width: visionBox.width * w,
            height: visionBox.height * h
        )
        let side = max(pxRect.width, pxRect.height) * 1.48
        let cropRect = CGRect(
            x: pxRect.midX - side * 0.5,
            y: pxRect.midY - side * 0.5,
            width: side,
            height: side
        ).intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral

        guard cropRect.width >= 10, cropRect.height >= 10,
              let cropped = cgImage.cropping(to: cropRect) else { return nil }

        let targetSide = min(maxSide, max(cropped.width, cropped.height))
        let scale = CGFloat(targetSide) / CGFloat(max(cropped.width, cropped.height))
        let outW = max(16, Int((CGFloat(cropped.width) * scale).rounded()))
        let outH = max(16, Int((CGFloat(cropped.height) * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let resized = ctx.makeImage() else { return nil }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, resized, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

// MARK: - Phase 3: On-Device Vision Body Pose Detector (Auto Body Liquify)

public struct PhotoLiquifyDetectedBody: Identifiable, Sendable {
    public let id: UUID
    public let index: Int
    public let adjustment: PhotoLiquifyBodyAdjustment
    public let avatarJPEGData: Data?

    public init(id: UUID, index: Int, adjustment: PhotoLiquifyBodyAdjustment, avatarJPEGData: Data?) {
        self.id = id
        self.index = index
        self.adjustment = adjustment
        self.avatarJPEGData = avatarJPEGData
    }
}

public struct PhotoLiquifyBodyAnchorDetector: Sendable {
    public init() {}

    /// 3-Signal Fusion Body Detector:
    /// 1. `VNDetectHumanRectanglesRequest` (`upperBodyOnly = false`) for clean, tight full-body boxes.
    /// 2. `VNDetectHumanBodyPoseRequest` (confidence >= 0.35 + anatomical sanity validation) for exact joints.
    /// 3. `personMask` silhouette edge scanning + human anthropometry to accurately locate waist & legs even when
    ///    knees/ankles are occluded by skirts, dark pants, or pose dropouts.
    public func detectBodies(
        in cgImage: CGImage,
        personMask: [Float]? = nil,
        maskGridSize: Int = 224,
        existingAdjustments: [PhotoLiquifyBodyAdjustment] = []
    ) -> [PhotoLiquifyDetectedBody] {
        autoreleasepool {
            let width = Double(cgImage.width)
            let height = Double(cgImage.height)
            guard width >= 16, height >= 16 else { return [] }

            let minSide = min(width, height)
            let scaleX = width / minSide
            let scaleY = height / minSide

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let humanReq = VNDetectHumanRectanglesRequest()
            humanReq.upperBodyOnly = false
            let poseReq = VNDetectHumanBodyPoseRequest()

            do {
                try handler.perform([humanReq, poseReq])
            } catch {
                // Fall back to pose-only if full-body human rect fails on older models
                _ = try? handler.perform([poseReq])
            }

            // Convert full-body human rectangles from Vision bottom-left to top-left normalized CGRect
            let rawHumanRects: [CGRect] = (humanReq.results ?? [])
                .filter { $0.confidence >= 0.45 && $0.boundingBox.width > 0.03 && $0.boundingBox.height > 0.08 }
                .map { obs in
                    let b = obs.boundingBox
                    return CGRect(
                        x: Double(b.minX),
                        y: Double(1.0 - b.maxY),
                        width: Double(b.width),
                        height: Double(b.height)
                    )
                }
                .sorted { ($0.width * $0.height) > ($1.width * $1.height) }

            // Non-maximum suppression (IoU > 0.55) to avoid duplicate boxes on the same person
            var humanRects: [CGRect] = []
            for r in rawHumanRects {
                let isDup = humanRects.contains { existing in
                    let inter = existing.intersection(r)
                    guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
                    let interArea = inter.width * inter.height
                    let unionArea = existing.width * existing.height + r.width * r.height - interArea
                    return unionArea > 0 && (interArea / unionArea) > 0.55
                }
                if !isDup {
                    humanRects.append(r)
                }
                if humanRects.count >= 16 { break }
            }

            // Extract sanitized high-confidence pose skeletons
            struct CleanPose {
                var head: PhotoLiquifyPoint?
                var neck: PhotoLiquifyPoint?
                var lShoulder: PhotoLiquifyPoint?
                var rShoulder: PhotoLiquifyPoint?
                var lHip: PhotoLiquifyPoint?
                var rHip: PhotoLiquifyPoint?
                var root: PhotoLiquifyPoint?
                var lKnee: PhotoLiquifyPoint?
                var rKnee: PhotoLiquifyPoint?
                var lAnkle: PhotoLiquifyPoint?
                var rAnkle: PhotoLiquifyPoint?
                var coreCenter: PhotoLiquifyPoint
            }

            var poses: [CleanPose] = []
            for obs in (poseReq.results ?? []).prefix(20) {
                guard let joints = try? obs.recognizedPoints(.all) else { continue }

                func pt(_ name: VNHumanBodyPoseObservation.JointName, minConf: Float = 0.35) -> PhotoLiquifyPoint? {
                    guard let j = joints[name], j.confidence >= minConf else { return nil }
                    let x = Double(j.location.x)
                    let y = Double(1.0 - j.location.y)
                    guard x >= 0.0, x <= 1.0, y >= 0.0, y <= 1.0 else { return nil }
                    return PhotoLiquifyPoint(x: x, y: y)
                }

                let headPts = [pt(.nose), pt(.leftEye), pt(.rightEye), pt(.leftEar), pt(.rightEar)].compactMap { $0 }
                let head: PhotoLiquifyPoint? = headPts.isEmpty ? nil : PhotoLiquifyPoint(
                    x: headPts.map(\.x).reduce(0, +) / Double(headPts.count),
                    y: headPts.map(\.y).reduce(0, +) / Double(headPts.count)
                )
                let neck = pt(.neck)
                let lShoulder = pt(.leftShoulder)
                let rShoulder = pt(.rightShoulder)
                let lHip = pt(.leftHip)
                let rHip = pt(.rightHip)
                let root = pt(.root)
                let lKnee = pt(.leftKnee)
                let rKnee = pt(.rightKnee)
                let lAnkle = pt(.leftAnkle)
                let rAnkle = pt(.rightAnkle)

                let upperPts = [head, neck, lShoulder, rShoulder, lHip, rHip, root].compactMap { $0 }
                guard upperPts.count >= 2 else { continue }
                let cx = upperPts.map(\.x).reduce(0, +) / Double(upperPts.count)
                let cy = upperPts.map(\.y).reduce(0, +) / Double(upperPts.count)

                poses.append(CleanPose(
                    head: head,
                    neck: neck,
                    lShoulder: lShoulder,
                    rShoulder: rShoulder,
                    lHip: lHip,
                    rHip: rHip,
                    root: root,
                    lKnee: lKnee,
                    rKnee: rKnee,
                    lAnkle: lAnkle,
                    rAnkle: rAnkle,
                    coreCenter: PhotoLiquifyPoint(x: cx, y: cy)
                ))
            }

            // Silhouette scanning helper using the precomputed person segmentation mask
            let hasValidMask = (personMask != nil && personMask!.count == maskGridSize * maskGridSize && maskGridSize >= 32)
            func scanSilhouetteSpan(atY normY: Double, minX: Double, maxX: Double) -> (left: Double, right: Double)? {
                guard hasValidMask, let mask = personMask else { return nil }
                let g = maskGridSize
                let row = max(0, min(g - 1, Int(normY * Double(g))))
                let xStart = max(0, min(g - 1, Int(minX * Double(g))))
                let xEnd = max(xStart, min(g - 1, Int(maxX * Double(g))))
                let rowBase = row * g
                var foundL: Int?
                var foundR: Int?
                for x in xStart...xEnd {
                    if mask[rowBase + x] >= 0.42 {
                        if foundL == nil { foundL = x }
                        foundR = x
                    }
                }
                guard let l = foundL, let r = foundR, (r - l) >= 2 else { return nil }
                return ((Double(l) + 0.5) / Double(g), (Double(r) + 0.5) / Double(g))
            }

            // Pair each full-body human rectangle with its best matching pose (and keep unmatched poses as fallback)
            var usedPoseIndices: Set<Int> = []
            var candidates: [(rect: CGRect?, pose: CleanPose?)] = []

            for rect in humanRects {
                var bestIdx: Int?
                var bestDist = Double.greatestFiniteMagnitude
                for (i, p) in poses.enumerated() where !usedPoseIndices.contains(i) {
                    let ptCG = CGPoint(x: p.coreCenter.x, y: p.coreCenter.y)
                    let expanded = rect.insetBy(dx: -rect.width * 0.12, dy: -rect.height * 0.08)
                    guard expanded.contains(ptCG) else { continue }
                    let dist = hypot(p.coreCenter.x - Double(rect.midX), p.coreCenter.y - Double(rect.minY + rect.height * 0.35))
                    if dist < bestDist {
                        bestDist = dist
                        bestIdx = i
                    }
                }
                if let idx = bestIdx {
                    usedPoseIndices.insert(idx)
                    candidates.append((rect: rect, pose: poses[idx]))
                } else {
                    // Full-body box without high-confidence pose -> still fully usable via anthropometry + silhouette!
                    candidates.append((rect: rect, pose: nil))
                }
            }

            // Add remaining unmatched high-confidence poses (e.g. tight half-body crops where full-body rect missed)
            for (i, p) in poses.enumerated() where !usedPoseIndices.contains(i) {
                guard (p.lShoulder != nil && p.rShoulder != nil) || (p.lHip != nil && p.rHip != nil) else { continue }
                candidates.append((rect: nil, pose: p))
            }

            var rawItems: [(area: Double, adj: PhotoLiquifyBodyAdjustment, cropRectNorm: CGRect)] = []
            var usedExistingIDs: Set<UUID> = []

            for cand in candidates.prefix(16) {
                let rect = cand.rect
                let pose = cand.pose

                // 1. Derive clean bounding box & anatomical reference frame
                let boxX: Double
                let boxY: Double
                let boxW: Double
                let boxH: Double

                if let r = rect {
                    boxX = max(0.0, Double(r.minX))
                    boxY = max(0.0, Double(r.minY))
                    boxW = min(1.0 - boxX, max(0.04, Double(r.width)))
                    boxH = min(1.0 - boxY, max(0.08, Double(r.height)))
                } else if let p = pose {
                    // Build clean anatomically padded box from core joints (never stretched by noisy limbs)
                    let refPts = [p.head, p.neck, p.lShoulder, p.rShoulder, p.lHip, p.rHip, p.root, p.lKnee, p.rKnee, p.lAnkle, p.rAnkle].compactMap { $0 }
                    let sSpan = (p.lShoulder != nil && p.rShoulder != nil)
                        ? abs(p.lShoulder!.x - p.rShoulder!.x)
                        : max(0.08, (refPts.map(\.x).max() ?? 0.6) - (refPts.map(\.x).min() ?? 0.4))
                    let cx = p.coreCenter.x
                    let padX = max(0.04, sSpan * 0.85)
                    let topY = (p.head?.y ?? p.neck?.y ?? (refPts.map(\.y).min() ?? 0.15)) - sSpan * 0.65
                    let botY = (refPts.map(\.y).max() ?? 0.85) + sSpan * 0.35
                    boxX = max(0.0, cx - padX)
                    boxY = max(0.0, topY)
                    boxW = min(1.0 - boxX, max(0.06, padX * 2.0))
                    boxH = min(1.0 - boxY, max(0.12, botY - boxY))
                } else {
                    continue
                }

                // Helper: keep pose joint only if it falls inside a sane margin of the person's box
                func sane(_ pt: PhotoLiquifyPoint?) -> PhotoLiquifyPoint? {
                    guard let pt else { return nil }
                    guard pt.x >= boxX - boxW * 0.15 && pt.x <= boxX + boxW * 1.15 &&
                          pt.y >= boxY - boxH * 0.08 && pt.y <= boxY + boxH * 1.08 else {
                        return nil
                    }
                    return pt
                }

                let headPt = sane(pose?.head)
                let neckPt = sane(pose?.neck)
                let lShoulder = sane(pose?.lShoulder)
                let rShoulder = sane(pose?.rShoulder)
                let lHip = sane(pose?.lHip)
                let rHip = sane(pose?.rHip)
                let rootPt = sane(pose?.root)
                let lKnee = sane(pose?.lKnee)
                let rKnee = sane(pose?.rKnee)
                let lAnkle = sane(pose?.lAnkle)
                let rAnkle = sane(pose?.rAnkle)

                // 2. Head & Shoulder anchors (anatomical fallback if pose joints absent)
                let boxAspect = (boxH * scaleY) / max(0.01, boxW * scaleX)
                let isLikelyFullBody = boxAspect >= 1.85 || lAnkle != nil || rAnkle != nil || lKnee != nil || rKnee != nil

                let defaultShoulderY = boxY + boxH * (isLikelyFullBody ? 0.21 : 0.30)
                let shoulderMidX: Double
                let shoulderMidY: Double
                if let ls = lShoulder, let rs = rShoulder {
                    shoulderMidX = (ls.x + rs.x) * 0.5
                    shoulderMidY = (ls.y + rs.y) * 0.5
                } else if let n = neckPt {
                    shoulderMidX = n.x
                    shoulderMidY = n.y + boxH * 0.03
                } else {
                    shoulderMidX = boxX + boxW * 0.5
                    shoulderMidY = defaultShoulderY
                }

                let shoulderSpanX: Double
                if let ls = lShoulder, let rs = rShoulder {
                    // Guard against extreme side-profile collapse
                    shoulderSpanX = max(boxW * 0.32, min(boxW * 0.85, abs(ls.x - rs.x)))
                } else {
                    shoulderSpanX = boxW * 0.52
                }
                let torsoWidth = max(0.025, shoulderSpanX * scaleX)

                // 3. Hip & Torso Height (strictly below shoulders!)
                let estimatedTorsoH = isLikelyFullBody
                    ? max(boxH * 0.24, min(boxH * 0.34, shoulderSpanX * (scaleX / scaleY) * 1.28))
                    : max(boxH * 0.34, min(boxH * 0.52, shoulderSpanX * (scaleX / scaleY) * 1.25))

                let hipMidX: Double
                let hipMidY: Double
                if let lh = lHip, let rh = rHip, ((lh.y + rh.y) * 0.5) > shoulderMidY + 0.04 {
                    hipMidX = (lh.x + rh.x) * 0.5
                    hipMidY = (lh.y + rh.y) * 0.5
                } else if let rt = rootPt, rt.y > shoulderMidY + 0.04 {
                    hipMidX = rt.x
                    hipMidY = rt.y
                } else {
                    hipMidX = shoulderMidX
                    hipMidY = min(boxY + boxH * 0.88, shoulderMidY + estimatedTorsoH)
                }
                let torsoH = max(0.04, hipMidY - shoulderMidY)

                // 4. Head center (always strictly above shoulders)
                let headCenter: PhotoLiquifyPoint
                if let hp = headPt, hp.y < shoulderMidY {
                    headCenter = hp
                } else if let np = neckPt {
                    headCenter = PhotoLiquifyPoint(x: np.x, y: max(boxY + 0.02, np.y - torsoH * 0.28))
                } else {
                    headCenter = PhotoLiquifyPoint(x: shoulderMidX, y: boxY + boxH * (isLikelyFullBody ? 0.10 : 0.15))
                }
                let headRadius = max(0.02, min(torsoWidth * 0.48, torsoH * scaleY * 0.34))

                // 5. Waist anchors (55% down from shoulders to hips, refined by person silhouette edge scan!)
                let waistY = shoulderMidY + torsoH * 0.55
                let waistCenterX = shoulderMidX * 0.45 + hipMidX * 0.55
                let torsoCenter = PhotoLiquifyPoint(x: waistCenterX, y: waistY)

                let minWaistHalf = shoulderSpanX * 0.28
                let maxWaistHalf = shoulderSpanX * 0.52
                var leftWaistX = waistCenterX - shoulderSpanX * 0.40
                var rightWaistX = waistCenterX + shoulderSpanX * 0.40

                if let span = scanSilhouetteSpan(
                    atY: waistY,
                    minX: max(boxX, waistCenterX - shoulderSpanX * 0.60),
                    maxX: min(boxX + boxW, waistCenterX + shoulderSpanX * 0.60)
                ) {
                    let lHalf = min(max(waistCenterX - span.left, minWaistHalf), maxWaistHalf)
                    let rHalf = min(max(span.right - waistCenterX, minWaistHalf), maxWaistHalf)
                    leftWaistX = waistCenterX - lHalf
                    rightWaistX = waistCenterX + rHalf
                }
                let leftWaist = PhotoLiquifyPoint(x: leftWaistX, y: waistY)
                let rightWaist = PhotoLiquifyPoint(x: rightWaistX, y: waistY)

                // 6. Legs detection (Pose + Full-Body Box + Silhouette Bottom!)
                let boxBottom = boxY + boxH
                let lowerSpan = boxBottom - hipMidY
                let poseHasLegs = (lKnee != nil && lKnee!.y > hipMidY + 0.03)
                    || (rKnee != nil && rKnee!.y > hipMidY + 0.03)
                    || (lAnkle != nil && lAnkle!.y > hipMidY + 0.06)
                    || (rAnkle != nil && rAnkle!.y > hipMidY + 0.06)
                let boxHasLegs = lowerSpan >= max(0.09, torsoH * 0.55)
                let hasLegs = poseHasLegs || boxHasLegs

                // Anatomically validated kneeY & ankleY
                let validKneeYs = [lKnee?.y, rKnee?.y].compactMap { $0 }.filter { $0 > hipMidY + 0.03 && $0 < boxBottom + 0.02 }
                let kneeY = validKneeYs.isEmpty
                    ? min(boxBottom - 0.02, hipMidY + min(lowerSpan * 0.52, torsoH * 0.85))
                    : (validKneeYs.reduce(0, +) / Double(validKneeYs.count))

                let validAnkleYs = [lAnkle?.y, rAnkle?.y].compactMap { $0 }.filter { $0 > kneeY + 0.03 && $0 <= min(1.0, boxBottom + 0.03) }
                let ankleY = validAnkleYs.isEmpty
                    ? min(0.98, max(kneeY + 0.04, boxBottom - 0.02))
                    : (validAnkleYs.reduce(0, +) / Double(validAnkleYs.count))

                let thighY = hipMidY + (kneeY - hipMidY) * 0.48
                let calfY = kneeY + (ankleY - kneeY) * 0.44

                let defaultHipHalf = shoulderSpanX * 0.30
                let leftHipX = (lHip != nil && rHip != nil) ? min(lHip!.x, rHip!.x) : (hipMidX - defaultHipHalf)
                let rightHipX = (lHip != nil && rHip != nil) ? max(lHip!.x, rHip!.x) : (hipMidX + defaultHipHalf)
                let leftKneeX = (lKnee != nil && rKnee != nil) ? min(lKnee!.x, rKnee!.x) : (hipMidX - defaultHipHalf * 0.85)
                let rightKneeX = (lKnee != nil && rKnee != nil) ? max(lKnee!.x, rKnee!.x) : (hipMidX + defaultHipHalf * 0.85)
                let leftAnkleX = (lAnkle != nil && rAnkle != nil) ? min(lAnkle!.x, rAnkle!.x) : (hipMidX - defaultHipHalf * 0.75)
                let rightAnkleX = (lAnkle != nil && rAnkle != nil) ? max(lAnkle!.x, rAnkle!.x) : (hipMidX + defaultHipHalf * 0.75)

                let legHalfW = max(0.012, shoulderSpanX * 0.22)
                let legRadius = max(0.015, legHalfW * scaleX * 1.45)

                let lThighCenter = PhotoLiquifyPoint(x: (leftHipX + leftKneeX) * 0.5, y: thighY)
                let rThighCenter = PhotoLiquifyPoint(x: (rightHipX + rightKneeX) * 0.5, y: thighY)
                var lThighOuterX = lThighCenter.x - legHalfW
                var rThighOuterX = rThighCenter.x + legHalfW

                if hasLegs, let tSpan = scanSilhouetteSpan(
                    atY: thighY,
                    minX: max(boxX, hipMidX - shoulderSpanX * 0.65),
                    maxX: min(boxX + boxW, hipMidX + shoulderSpanX * 0.65)
                ) {
                    lThighOuterX = min(lThighCenter.x - legHalfW * 0.45, max(hipMidX - shoulderSpanX * 0.58, tSpan.left))
                    rThighOuterX = max(rThighCenter.x + legHalfW * 0.45, min(hipMidX + shoulderSpanX * 0.58, tSpan.right))
                }

                let lCalfCenter = PhotoLiquifyPoint(x: (leftKneeX + leftAnkleX) * 0.5, y: calfY)
                let rCalfCenter = PhotoLiquifyPoint(x: (rightKneeX + rightAnkleX) * 0.5, y: calfY)
                var lCalfOuterX = lCalfCenter.x - legHalfW * 0.80
                var rCalfOuterX = rCalfCenter.x + legHalfW * 0.80

                if hasLegs, let cSpan = scanSilhouetteSpan(
                    atY: calfY,
                    minX: max(boxX, hipMidX - shoulderSpanX * 0.60),
                    maxX: min(boxX + boxW, hipMidX + shoulderSpanX * 0.60)
                ) {
                    lCalfOuterX = min(lCalfCenter.x - legHalfW * 0.35, max(hipMidX - shoulderSpanX * 0.52, cSpan.left))
                    rCalfOuterX = max(rCalfCenter.x + legHalfW * 0.35, min(hipMidX + shoulderSpanX * 0.52, cSpan.right))
                }

                let matchedExisting = existingAdjustments.first { existing in
                    guard !usedExistingIDs.contains(existing.id) else { return false }
                    let dist = hypot(existing.torsoCenter.x - torsoCenter.x, existing.torsoCenter.y - torsoCenter.y)
                    return dist < max(0.08, boxW * 0.85)
                }
                if let matchedExisting {
                    usedExistingIDs.insert(matchedExisting.id)
                }

                let resolvedLeftHip = lHip ?? PhotoLiquifyPoint(x: leftHipX, y: hipMidY)
                let resolvedRightHip = rHip ?? PhotoLiquifyPoint(x: rightHipX, y: hipMidY)
                let resolvedLeftKnee = lKnee ?? (hasLegs ? PhotoLiquifyPoint(x: leftKneeX, y: kneeY) : nil)
                let resolvedRightKnee = rKnee ?? (hasLegs ? PhotoLiquifyPoint(x: rightKneeX, y: kneeY) : nil)
                let resolvedLeftAnkle = lAnkle ?? (hasLegs ? PhotoLiquifyPoint(x: leftAnkleX, y: ankleY) : nil)
                let resolvedRightAnkle = rAnkle ?? (hasLegs ? PhotoLiquifyPoint(x: rightAnkleX, y: ankleY) : nil)

                let adj = PhotoLiquifyBodyAdjustment(
                    id: matchedExisting?.id ?? UUID(),
                    boxX: boxX,
                    boxY: boxY,
                    boxWidth: boxW,
                    boxHeight: boxH,
                    headCenter: headCenter,
                    headRadius: headRadius,
                    torsoCenter: torsoCenter,
                    torsoWidth: torsoWidth,
                    leftWaist: leftWaist,
                    rightWaist: rightWaist,
                    hasLegs: hasLegs,
                    hipY: hipMidY,
                    ankleY: ankleY,
                    leftHip: resolvedLeftHip,
                    rightHip: resolvedRightHip,
                    leftKnee: resolvedLeftKnee,
                    rightKnee: resolvedRightKnee,
                    leftAnkle: resolvedLeftAnkle,
                    rightAnkle: resolvedRightAnkle,
                    leftThighOuter: PhotoLiquifyPoint(x: lThighOuterX, y: thighY),
                    rightThighOuter: PhotoLiquifyPoint(x: rThighOuterX, y: thighY),
                    leftThighCenter: lThighCenter,
                    rightThighCenter: rThighCenter,
                    leftCalfOuter: PhotoLiquifyPoint(x: lCalfOuterX, y: calfY),
                    rightCalfOuter: PhotoLiquifyPoint(x: rCalfOuterX, y: calfY),
                    leftCalfCenter: lCalfCenter,
                    rightCalfCenter: rCalfCenter,
                    legRadius: legRadius,
                    slimWaist: matchedExisting?.slimWaist ?? 0,
                    slimLegs: matchedExisting?.slimLegs ?? 0,
                    elongateLegs: matchedExisting?.elongateLegs ?? 0,
                    smallHead: matchedExisting?.smallHead ?? 0
                )

                let upperCrop = CGRect(
                    x: max(0, headCenter.x - boxW * 0.35),
                    y: max(0, boxY),
                    width: min(1.0, boxW * 0.70),
                    height: min(1.0, max(boxW * 0.70, torsoH * 1.15))
                )
                rawItems.append((area: boxW * boxH, adj: adj, cropRectNorm: upperCrop))
            }

            rawItems.sort { $0.area > $1.area }
            return rawItems.enumerated().map { idx, item in
                let avatar = makeBodyAvatarJPEG(from: cgImage, topLeftNormRect: item.cropRectNorm, maxSide: 120)
                return PhotoLiquifyDetectedBody(id: item.adj.id, index: idx + 1, adjustment: item.adj, avatarJPEGData: avatar)
            }
        }
    }

    private func makeBodyAvatarJPEG(from cgImage: CGImage, topLeftNormRect: CGRect, maxSide: Int) -> Data? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let pxRect = CGRect(
            x: topLeftNormRect.minX * w,
            y: topLeftNormRect.minY * h,
            width: topLeftNormRect.width * w,
            height: topLeftNormRect.height * h
        )
        let side = max(pxRect.width, pxRect.height)
        let cropRect = CGRect(
            x: pxRect.midX - side * 0.5,
            y: pxRect.minY,
            width: side,
            height: side
        ).intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral

        guard cropRect.width >= 10, cropRect.height >= 10,
              let cropped = cgImage.cropping(to: cropRect) else { return nil }

        let targetSide = min(maxSide, max(cropped.width, cropped.height))
        let scale = CGFloat(targetSide) / CGFloat(max(cropped.width, cropped.height))
        let outW = max(16, Int((CGFloat(cropped.width) * scale).rounded()))
        let outH = max(16, Int((CGFloat(cropped.height) * scale).rounded()))
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let resized = ctx.makeImage() else { return nil }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, resized, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}

// MARK: - Phase 3: On-Device Person Segmentation Mask for Background Straight-Line Protection

public struct PhotoLiquifyPersonMaskGenerator: Sendable {
    public init() {}

    public func generateMask(from cgImage: CGImage, gridSize: Int = 224) -> [Float]? {
        autoreleasepool {
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            return runSegmentation(handler: handler, gridSize: gridSize)
        }
    }

    public func generateMask(from ciImage: CIImage, gridSize: Int = 224) -> [Float]? {
        autoreleasepool {
            let handler = VNImageRequestHandler(ciImage: ciImage, orientation: .up, options: [:])
            return runSegmentation(handler: handler, gridSize: gridSize)
        }
    }

    private func runSegmentation(handler: VNImageRequestHandler, gridSize: Int) -> [Float]? {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        do {
            try handler.perform([req])
        } catch {
            return nil
        }
        guard let obs = req.results?.first else { return nil }
        let pb = obs.pixelBuffer
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let srcW = CVPixelBufferGetWidth(pb)
        let srcH = CVPixelBufferGetHeight(pb)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        guard srcW >= 4, srcH >= 4 else { return nil }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let g = max(32, gridSize)
        var mask = [Float](repeating: 0, count: g * g)

        for y in 0..<g {
            let sy = min(srcH - 1, Int((Double(y) + 0.5) / Double(g) * Double(srcH)))
            let srcRow = sy * bytesPerRow
            let dstRow = y * g
            for x in 0..<g {
                let sx = min(srcW - 1, Int((Double(x) + 0.5) / Double(g) * Double(srcW)))
                mask[dstRow + x] = Float(ptr[srcRow + sx]) / 255.0
            }
        }

        // Dilate slightly (3x3 max) so body contours have room to slim inward cleanly,
        // then 2-pass 3x3 box blur for a seamless, halo-free silhouette transition.
        var dilated = mask
        for y in 1..<(g - 1) {
            let row = y * g
            for x in 1..<(g - 1) {
                var m = mask[row + x]
                m = max(m, mask[row - g + x - 1], mask[row - g + x], mask[row - g + x + 1])
                m = max(m, mask[row + x - 1], mask[row + x + 1])
                m = max(m, mask[row + g + x - 1], mask[row + g + x], mask[row + g + x + 1])
                dilated[row + x] = m
            }
        }

        var blurred = dilated
        for _ in 0..<2 {
            for y in 1..<(g - 1) {
                let row = y * g
                for x in 1..<(g - 1) {
                    let sum = dilated[row - g + x - 1] + dilated[row - g + x] + dilated[row - g + x + 1]
                        + dilated[row + x - 1] + dilated[row + x] + dilated[row + x + 1]
                        + dilated[row + g + x - 1] + dilated[row + g + x] + dilated[row + g + x + 1]
                    blurred[row + x] = sum / 9.0
                }
            }
            dilated = blurred
        }
        return blurred
    }
}
