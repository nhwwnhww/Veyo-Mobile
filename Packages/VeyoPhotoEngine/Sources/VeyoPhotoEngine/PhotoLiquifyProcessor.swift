import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import VeyoMobileCore
import Vision

/// GPU-accelerated single-pass Metal `CIImageProcessorKernel` that warps an input image
/// using a pre-composed 2D normalized source-UV lookup field (`RG32Float`).
private final class LiquifyMetalProcessorKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var cachedPipeline: MTLComputePipelineState?
    private static nonisolated(unsafe) var cachedDeviceID: UInt64 = 0

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void liquify_warp(
        texture2d<float, access::sample> inTex [[texture(0)]],
        texture2d<float, access::sample> fieldTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = outTex.get_width();
        uint outH = outTex.get_height();
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);

        float2 uv = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
        float2 srcUV = fieldTex.sample(linearSampler, uv).rg;
        srcUV = clamp(srcUV, float2(0.0f), float2(1.0f));

        float4 color = inTex.sample(linearSampler, srcUV);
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

        let pipelineState = try pipeline(for: device)
        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(fieldTex, index: 1)
        encoder.setTexture(outTex, index: 2)

        let threadsPerGroup = MTLSize(width: 16, height: 16, depth: 1)
        let threadsPerGrid = MTLSize(width: outTex.width, height: outTex.height, depth: 1)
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
        self.gridSize = max(64, min(gridSize, 320))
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

        let resolvedMask: [Float]?
        if settings.protectBackground {
            if let provided = personMask, provided.count == gridSize * gridSize {
                resolvedMask = provided
            } else {
                resolvedMask = PhotoLiquifyPersonMaskGenerator().generateMask(from: inputImage, gridSize: gridSize)
            }
        } else {
            resolvedMask = nil
        }

        let aspect = Double(extent.width / extent.height)
        let (fieldData, gridW, gridH) = buildWarpField(
            settings: settings,
            aspectRatio: aspect,
            personMask: resolvedMask
        )

        let args: [String: Any] = [
            "extent": extent,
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
        personMask: [Float]?
    ) -> (Data, Int, Int) {
        let gW = gridSize
        let gH = gridSize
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

        // 5. Phase 3 Photographic Leg Elongation (uniform horizontal-band stretch keeps floor/wall lines straight)
        let maxLegStretchBody = settings.bodyAdjustments
            .filter { $0.hasLegs && $0.elongateLegs > 0.01 && ($0.ankleY - $0.hipY) > 0.08 }
            .max { $0.elongateLegs < $1.elongateLegs }
        if let legBody = maxLegStretchBody {
            applyVerticalLegElongation(
                legBody,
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

        // 1. Small Face (subtle head-to-shoulder proportion refinement)
        if face.smallFace > 0.01 {
            let curve = aestheticCurve(face.smallFace)
            applyRadialStamp(
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                centerU: cU,
                centerV: cV,
                radius: fR * 1.18,
                strength: curve * 0.24,
                isPinch: true,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 2. Slim Face (anatomical lower-cheek & masseter contour inward, preserving cheekbones/ears)
        if face.slimFace > 0.01 {
            let curve = aestheticCurve(face.slimFace)
            let cheekRadius = max(0.015, fR * 0.58)
            let midRadius = max(0.013, fR * 0.48)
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
                    deltaU: (cU - ku) * 0.088 * curve,
                    deltaV: (cV - kv) * 0.088 * curve * 0.18,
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
                    deltaU: (cU - mu) * 0.055 * curve,
                    deltaV: (cV - mv) * 0.055 * curve * 0.16,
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
            let jawRadius = max(0.014, fR * 0.50)
            let pullFactor = 0.082 * curve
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
                deltaU: (cU - chU) * 0.024 * curve,
                deltaV: (cV - chV) * 0.030 * curve,
                radius: max(0.012, fR * 0.40),
                strength: 1.0,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 4. Enlarge Eyes (aesthetic subtle +3%...+11% brightening without warping eyebrows/bridge)
        if face.eyeEnlarge > 0.01 {
            let curve = aestheticCurve(face.eyeEnlarge)
            let eR = max(0.008, face.eyeRadius * 1.38)
            for eye in [face.leftEye, face.rightEye] {
                applyRadialStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: eye.x,
                    centerV: eye.y,
                    radius: eR,
                    strength: curve * 0.34,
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
            let nR = max(0.008, fR * 0.19)
            let pull = 0.125 * curve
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
        // 1. Small Head (gentle proportion refinement for head-to-body ratio)
        if body.smallHead > 0.01 {
            let curve = aestheticCurve(body.smallHead)
            applyRadialStamp(
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                centerU: body.headCenter.x,
                centerV: body.headCenter.y,
                radius: max(0.02, body.headRadius * 1.32),
                strength: curve * 0.26,
                isPinch: true,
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

        // 3. Slim Legs (outer thigh & outer calf taper toward each leg's center axis)
        if body.hasLegs && body.slimLegs > 0.01 {
            let curve = aestheticCurve(body.slimLegs)
            let thighR = max(0.016, body.legRadius * 1.05)
            let calfR = max(0.014, body.legRadius * 0.88)

            let thighPairs: [(PhotoLiquifyPoint, PhotoLiquifyPoint)] = [
                (body.leftThighOuter, body.leftThighCenter),
                (body.rightThighOuter, body.rightThighCenter)
            ]
            for (outer, center) in thighPairs {
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: outer.x,
                    centerV: outer.y,
                    deltaU: (center.x - outer.x) * 0.105 * curve,
                    deltaV: 0,
                    radius: thighR,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }

            let calfPairs: [(PhotoLiquifyPoint, PhotoLiquifyPoint)] = [
                (body.leftCalfOuter, body.leftCalfCenter),
                (body.rightCalfOuter, body.rightCalfCenter)
            ]
            for (outer, center) in calfPairs {
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: outer.x,
                    centerV: outer.y,
                    deltaU: (center.x - outer.x) * 0.090 * curve,
                    deltaV: 0,
                    radius: calfR,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }
    }

    /// Photographic horizontal-band leg elongation across `[hipY, ankleY]`.
    /// Uniform across X so floor lines, baseboards, and vertical edges remain completely straight.
    private func applyVerticalLegElongation(
        _ body: PhotoLiquifyBodyAdjustment,
        field: inout [Float],
        scratch: inout [Float],
        gW: Int,
        gH: Int
    ) {
        let curve = aestheticCurve(body.elongateLegs)
        guard curve > 0.001 else { return }

        let yStart = min(max(body.hipY, 0.20), 0.82)
        let yEnd = min(0.985, max(yStart + 0.10, body.ankleY + 0.04))
        let span = yEnd - yStart
        guard span > 0.08 else { return }

        // Subtle photographic stretch up to ~8.5% of the leg band height
        let stretchAmp = 0.085 * curve * span

        for y in 0..<gH {
            let v = (Double(y) + 0.5) / Double(gH)
            let prevV: Double
            if v > yStart && v < yEnd {
                let local = (v - yStart) / span // 0...1
                let bell = pow(sin(Double.pi * local), 1.35)
                prevV = min(max(v - stretchAmp * bell, 0.0), 1.0)
            } else {
                prevV = v
            }
            let rowBase = y * gW * 2
            for x in 0..<gW {
                let u = (Double(x) + 0.5) / Double(gW)
                let (su, sv) = sampleFieldBilinear(field, gW: gW, gH: gH, u: u, v: prevV)
                let idx = rowBase + x * 2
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

    public func detectBodies(
        in cgImage: CGImage,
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
            let req = VNDetectHumanBodyPoseRequest()
            do {
                try handler.perform([req])
            } catch {
                return []
            }

            let observations = (req.results ?? []).prefix(16)
            var rawItems: [(area: Double, adj: PhotoLiquifyBodyAdjustment, cropRectNorm: CGRect)] = []
            var usedExistingIDs: Set<UUID> = []

            for obs in observations {
                guard let joints = try? obs.recognizedPoints(.all) else { continue }

                func pt(_ name: VNHumanBodyPoseObservation.JointName, minConf: Float = 0.20) -> PhotoLiquifyPoint? {
                    guard let j = joints[name], j.confidence >= minConf else { return nil }
                    // Vision normalized coords are bottom-left -> convert to top-left display space
                    return PhotoLiquifyPoint(x: Double(j.location.x), y: Double(1.0 - j.location.y))
                }

                let neck = pt(.neck)
                let nose = pt(.nose)
                let lShoulder = pt(.leftShoulder)
                let rShoulder = pt(.rightShoulder)
                let lHip = pt(.leftHip)
                let rHip = pt(.rightHip)
                let root = pt(.root)
                let lKnee = pt(.leftKnee)
                let rKnee = pt(.rightKnee)
                let lAnkle = pt(.leftAnkle)
                let rAnkle = pt(.rightAnkle)

                // Need at least shoulders or torso cues to anchor body liquify reliably
                guard (lShoulder != nil && rShoulder != nil) || (lHip != nil && rHip != nil) || (neck != nil && root != nil) else {
                    continue
                }

                let validPts = [neck, nose, lShoulder, rShoulder, lHip, rHip, root, lKnee, rKnee, lAnkle, rAnkle].compactMap { $0 }
                guard validPts.count >= 3 else { continue }

                let xs = validPts.map(\.x)
                let ys = validPts.map(\.y)
                let minX = max(0.0, (xs.min() ?? 0.3) - 0.04)
                let maxX = min(1.0, (xs.max() ?? 0.7) + 0.04)
                let minY = max(0.0, (ys.min() ?? 0.1) - 0.05)
                let maxY = min(1.0, (ys.max() ?? 0.9) + 0.04)
                let boxW = max(0.04, maxX - minX)
                let boxH = max(0.08, maxY - minY)

                let shoulderMid = PhotoLiquifyPoint(
                    x: ((lShoulder?.x ?? neck?.x ?? (minX + boxW * 0.5)) + (rShoulder?.x ?? neck?.x ?? (minX + boxW * 0.5))) * 0.5,
                    y: ((lShoulder?.y ?? neck?.y ?? (minY + boxH * 0.22)) + (rShoulder?.y ?? neck?.y ?? (minY + boxH * 0.22))) * 0.5
                )
                let hipMid = PhotoLiquifyPoint(
                    x: root?.x ?? (((lHip?.x ?? shoulderMid.x) + (rHip?.x ?? shoulderMid.x)) * 0.5),
                    y: root?.y ?? (((lHip?.y ?? (shoulderMid.y + boxH * 0.35)) + (rHip?.y ?? (shoulderMid.y + boxH * 0.35))) * 0.5)
                )

                let shoulderSpanX: Double
                if let ls = lShoulder, let rs = rShoulder {
                    shoulderSpanX = abs(ls.x - rs.x)
                } else if let lh = lHip, let rh = rHip {
                    shoulderSpanX = abs(lh.x - rh.x) * 1.15
                } else {
                    shoulderSpanX = boxW * 0.55
                }
                let torsoWidth = max(0.025, shoulderSpanX * scaleX)
                let torsoH = max(0.04, abs(hipMid.y - shoulderMid.y))

                // Head anchor above neck
                let headCenter: PhotoLiquifyPoint
                if let nose {
                    headCenter = nose
                } else if let neck {
                    headCenter = PhotoLiquifyPoint(x: neck.x, y: max(0.03, neck.y - torsoH * 0.28))
                } else {
                    headCenter = PhotoLiquifyPoint(x: shoulderMid.x, y: max(0.03, shoulderMid.y - torsoH * 0.34))
                }
                let headRadius = max(0.02, min(torsoWidth * 0.52, torsoH * scaleY * 0.34))

                // Waist sits ~56% down from shoulders to hips
                let waistY = shoulderMid.y + (hipMid.y - shoulderMid.y) * 0.56
                let waistHalfX = max(0.016, shoulderSpanX * 0.44)
                let torsoCenter = PhotoLiquifyPoint(x: (shoulderMid.x + hipMid.x) * 0.5, y: waistY)
                let leftWaist = PhotoLiquifyPoint(x: torsoCenter.x - waistHalfX, y: waistY)
                let rightWaist = PhotoLiquifyPoint(x: torsoCenter.x + waistHalfX, y: waistY)

                // Legs (thighs & calves)
                let hasLegs = (lKnee != nil || rKnee != nil) && (lHip != nil || rHip != nil || root != nil)
                let hipY = hipMid.y
                let kneeY = ((lKnee?.y ?? rKnee?.y) ?? min(0.95, hipY + torsoH * 0.72))
                let ankleY = ((lAnkle?.y ?? rAnkle?.y) ?? min(0.97, kneeY + (kneeY - hipY) * 0.85))

                let leftHipX = min(lHip?.x ?? (hipMid.x - waistHalfX * 0.7), rHip?.x ?? (hipMid.x - waistHalfX * 0.7))
                let rightHipX = max(lHip?.x ?? (hipMid.x + waistHalfX * 0.7), rHip?.x ?? (hipMid.x + waistHalfX * 0.7))
                let leftKneeX = min(lKnee?.x ?? leftHipX, rKnee?.x ?? leftHipX)
                let rightKneeX = max(lKnee?.x ?? rightHipX, rKnee?.x ?? rightHipX)
                let leftAnkleX = min(lAnkle?.x ?? leftKneeX, rAnkle?.x ?? leftKneeX)
                let rightAnkleX = max(lAnkle?.x ?? rightKneeX, rAnkle?.x ?? rightKneeX)

                let thighY = hipY + (kneeY - hipY) * 0.48
                let calfY = kneeY + (ankleY - kneeY) * 0.44
                let legHalfW = max(0.012, shoulderSpanX * 0.24)
                let legRadius = max(0.015, legHalfW * scaleX * 1.45)

                let lThighCenter = PhotoLiquifyPoint(x: (leftHipX + leftKneeX) * 0.5, y: thighY)
                let rThighCenter = PhotoLiquifyPoint(x: (rightHipX + rightKneeX) * 0.5, y: thighY)
                let lThighOuter = PhotoLiquifyPoint(x: lThighCenter.x - legHalfW, y: thighY)
                let rThighOuter = PhotoLiquifyPoint(x: rThighCenter.x + legHalfW, y: thighY)

                let lCalfCenter = PhotoLiquifyPoint(x: (leftKneeX + leftAnkleX) * 0.5, y: calfY)
                let rCalfCenter = PhotoLiquifyPoint(x: (rightKneeX + rightAnkleX) * 0.5, y: calfY)
                let lCalfOuter = PhotoLiquifyPoint(x: lCalfCenter.x - legHalfW * 0.82, y: calfY)
                let rCalfOuter = PhotoLiquifyPoint(x: rCalfCenter.x + legHalfW * 0.82, y: calfY)

                let matchedExisting = existingAdjustments.first { existing in
                    guard !usedExistingIDs.contains(existing.id) else { return false }
                    let dist = hypot(existing.torsoCenter.x - torsoCenter.x, existing.torsoCenter.y - torsoCenter.y)
                    return dist < max(0.08, boxW * 0.85)
                }
                if let matchedExisting {
                    usedExistingIDs.insert(matchedExisting.id)
                }

                let adj = PhotoLiquifyBodyAdjustment(
                    id: matchedExisting?.id ?? UUID(),
                    boxX: minX,
                    boxY: minY,
                    boxWidth: boxW,
                    boxHeight: boxH,
                    headCenter: headCenter,
                    headRadius: headRadius,
                    torsoCenter: torsoCenter,
                    torsoWidth: torsoWidth,
                    leftWaist: leftWaist,
                    rightWaist: rightWaist,
                    hasLegs: hasLegs,
                    hipY: hipY,
                    ankleY: ankleY,
                    leftThighOuter: lThighOuter,
                    rightThighOuter: rThighOuter,
                    leftThighCenter: lThighCenter,
                    rightThighCenter: rThighCenter,
                    leftCalfOuter: lCalfOuter,
                    rightCalfOuter: rCalfOuter,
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
                    y: max(0, minY),
                    width: min(1.0, boxW * 0.70),
                    height: min(1.0, max(boxW * 0.70, torsoH * 1.1))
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
