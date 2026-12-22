import CoreGraphics
import CoreImage
import Foundation
import Metal
import VeyoMobileCore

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

    public init(gridSize: Int = 160) {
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
}
