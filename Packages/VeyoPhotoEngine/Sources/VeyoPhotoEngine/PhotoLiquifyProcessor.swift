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
        settings: PhotoLiquifySettings
    ) -> CIImage {
        guard !settings.isDefault else { return inputImage }
        let extent = inputImage.extent
        guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
            return inputImage
        }

        let aspect = Double(extent.width / extent.height)
        let (fieldData, gridW, gridH) = buildWarpField(settings: settings, aspectRatio: aspect)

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
        aspectRatio: Double
    ) -> (Data, Int, Int) {
        let gW = gridSize
        let gH = gridSize
        let count = gW * gH

        // Aspect scaling so brush circles are geometrically round in pixel space
        let scaleX = aspectRatio >= 1.0 ? aspectRatio : 1.0
        let scaleY = aspectRatio >= 1.0 ? 1.0 : (1.0 / max(0.01, aspectRatio))

        // Interleaved RG32Float array storing (srcU, srcV) in CoreImage Y-up normalized UV [0, 1]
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

        // 1. Apply AI Auto Face Liquify adjustments first (non-destructive landmark-guided warps)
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

        // 2. Compose manual brush strokes cleanly on top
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
                    // Convert SwiftUI top-left Y-down to CoreImage/Metal Y-up
                    let u0 = p0.x
                    let v0 = 1.0 - p0.y
                    let u1 = p1.x
                    let v1 = 1.0 - p1.y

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
                    let cv = 1.0 - pt.y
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
                        centerV: 1.0 - pt.y,
                        radius: radius,
                        strength: strength,
                        scaleX: scaleX,
                        scaleY: scaleY
                    )
                }
            }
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
        let cV = 1.0 - face.faceCenter.y
        let fR = max(0.015, face.faceRadius)

        // 1. Small Face (gentle radial pinch around face center)
        if face.smallFace > 0.01 {
            let t = face.smallFace / 100.0
            applyRadialStamp(
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                centerU: cU,
                centerV: cV,
                radius: fR * 1.25,
                strength: t * 0.42,
                isPinch: true,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 2. Slim Face (pull left & right cheeks smoothly inward toward face center)
        if face.slimFace > 0.01 {
            let t = face.slimFace / 100.0
            let cheekRadius = max(0.015, fR * 0.68)
            let pullFactor = 0.16 * t
            for cheek in [face.leftCheek, face.rightCheek] {
                let ku = cheek.x
                let kv = 1.0 - cheek.y
                let du = (cU - ku) * pullFactor
                let dv = (cV - kv) * pullFactor * 0.45
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: ku,
                    centerV: kv,
                    deltaU: du,
                    deltaV: dv,
                    radius: cheekRadius,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }

        // 3. Jawline / V-Chin (taper lower jaw inward + subtle chin lift)
        if face.jawline > 0.01 {
            let t = face.jawline / 100.0
            let jawRadius = max(0.014, fR * 0.56)
            let pullFactor = 0.15 * t
            for jaw in [face.leftJaw, face.rightJaw] {
                let ju = jaw.x
                let jv = 1.0 - jaw.y
                let du = (cU - ju) * pullFactor
                let dv = (cV - jv) * pullFactor * 0.35
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: ju,
                    centerV: jv,
                    deltaU: du,
                    deltaV: dv,
                    radius: jawRadius,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
            let chU = face.chin.x
            let chV = 1.0 - face.chin.y
            applyPushStamp(
                field: &field,
                scratch: &scratch,
                gW: gW,
                gH: gH,
                centerU: chU,
                centerV: chV,
                deltaU: (cU - chU) * 0.05 * t,
                deltaV: (cV - chV) * 0.06 * t,
                radius: max(0.012, fR * 0.46),
                strength: 1.0,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }

        // 4. Enlarge Eyes (subtle radial bloat centered on left & right pupils)
        if face.eyeEnlarge > 0.01 {
            let t = face.eyeEnlarge / 100.0
            let eR = max(0.008, face.eyeRadius * 1.55)
            for eye in [face.leftEye, face.rightEye] {
                applyRadialStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: eye.x,
                    centerV: 1.0 - eye.y,
                    radius: eR,
                    strength: t * 0.65,
                    isPinch: false,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }

        // 5. Slim Nose (pull left & right nose wings gently toward nose bridge center)
        if face.slimNose > 0.01 {
            let t = face.slimNose / 100.0
            let nCenterU = face.noseCenter.x
            let nCenterV = 1.0 - face.noseCenter.y
            let nR = max(0.008, face.noseRadius * 1.25)
            let pull = 0.22 * t
            for wing in [face.leftNose, face.rightNose] {
                let wu = wing.x
                let wv = 1.0 - wing.y
                applyPushStamp(
                    field: &field,
                    scratch: &scratch,
                    gW: gW,
                    gH: gH,
                    centerU: wu,
                    centerV: wv,
                    deltaU: (nCenterU - wu) * pull,
                    deltaV: (nCenterV - wv) * pull * 0.2,
                    radius: nR,
                    strength: 1.0,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            }
        }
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
