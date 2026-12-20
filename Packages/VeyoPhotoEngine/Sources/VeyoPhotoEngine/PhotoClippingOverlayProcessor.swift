import CoreGraphics
import CoreImage
import Foundation
import Metal

private struct ClippingOverlayUniforms {
    var shadowThreshold: Float
    var highlightThreshold: Float
    var showShadow: UInt32
    var showHighlight: UInt32
}

/// GPU-accelerated single-pass Metal `CIImageProcessorKernel` that highlights shadow-clipped (crushed black)
/// pixels in sky blue and highlight-clipped (blown white) pixels in coral red on Display P3 `RGBA8` previews.
private final class PhotoClippingOverlayMetalKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var cachedPipeline: MTLComputePipelineState?
    private static nonisolated(unsafe) var cachedDeviceID: UInt64 = 0

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ClippingOverlayUniforms {
        float shadowThreshold;
        float highlightThreshold;
        uint showShadow;
        uint showHighlight;
    };

    kernel void photo_clipping_overlay(
        texture2d<float, access::read> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant ClippingOverlayUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }

        float4 c = inTex.read(gid);
        float maxC = max(c.r, max(c.g, c.b));
        float minC = min(c.r, min(c.g, c.b));

        if (u.showHighlight != 0u && minC >= u.highlightThreshold) {
            c = float4(1.0f, 0.353f, 0.322f, c.a);
        } else if (u.showShadow != 0u && maxC <= u.shadowThreshold) {
            c = float4(0.118f, 0.655f, 1.0f, c.a);
        }

        outTex.write(c, gid);
    }
    """

    private static func pipeline(for device: MTLDevice) throws -> MTLComputePipelineState {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedPipeline, cachedDeviceID == device.registryID {
            return cached
        }
        let library = try device.makeLibrary(source: metalSource, options: nil)
        guard let function = library.makeFunction(name: "photo_clipping_overlay") else {
            throw PhotoEngineError.renderFailed
        }
        let state = try device.makeComputePipelineState(function: function)
        cachedPipeline = state
        cachedDeviceID = device.registryID
        return state
    }

    override class var outputFormat: CIFormat { .RGBA8 }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBA8 }

    override class var synchronizeInputs: Bool { false }

    override class func roi(
        forInput input: Int32,
        arguments: [String: Any]?,
        outputRect: CGRect
    ) -> CGRect {
        outputRect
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
              uniformsData.count == MemoryLayout<ClippingOverlayUniforms>.stride else {
            return
        }

        let pipelineState = try pipeline(for: cmdBuf.device)
        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        uniformsData.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                encoder.setBytes(base, length: MemoryLayout<ClippingOverlayUniforms>.stride, index: 0)
            }
        }

        let threadsPerGroup = MTLSize(width: 16, height: 16, depth: 1)
        let threadsPerGrid = MTLSize(width: outTex.width, height: outTex.height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }
}

/// Preview-only GPU processor for shadow (blue) and highlight (red) clipping warnings.
final class PhotoClippingOverlayProcessor: @unchecked Sendable {
    func apply(
        to cgImage: CGImage,
        ciContext: CIContext,
        displayP3ColorSpace: CGColorSpace,
        showShadowClipping: Bool,
        showHighlightClipping: Bool,
        shadowThreshold: Float = 0.01,
        highlightThreshold: Float = 0.99
    ) -> CGImage? {
        guard showShadowClipping || showHighlightClipping else {
            return cgImage
        }

        // Bypass color management so Metal evaluates exact perceptual Display P3 0...1 pixel values.
        let rawCI = CIImage(cgImage: cgImage, options: [.colorSpace: NSNull()])
        let extent = rawCI.extent
        guard !extent.isEmpty else { return cgImage }

        var uniforms = ClippingOverlayUniforms(
            shadowThreshold: shadowThreshold,
            highlightThreshold: highlightThreshold,
            showShadow: showShadowClipping ? 1 : 0,
            showHighlight: showHighlightClipping ? 1 : 0
        )
        let uniformsData = withUnsafeBytes(of: &uniforms) { Data($0) }

        guard let overlaid = try? PhotoClippingOverlayMetalKernel.apply(
            withExtent: extent,
            inputs: [rawCI],
            arguments: ["uniforms": uniformsData]
        ) else {
            return cgImage
        }

        return ciContext.createCGImage(
            overlaid,
            from: extent,
            format: .RGBA8,
            colorSpace: displayP3ColorSpace
        )
    }
}
