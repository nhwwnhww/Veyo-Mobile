import CoreMedia
import CoreVideo
import Foundation
import Metal
import MetalKit
import os
import QuartzCore
import simd
import VeyoMobileCore

/// Zero-copy iOS Metal video grading and `MTKView` presentation renderer.
/// Uses `CVMetalTextureCache` for zero-copy 10-bit YCbCr input binding and `.rgba16Float`
/// intermediate textures for live 60fps grading + Display P3 OLED output.
public final class MobileVideoMetalRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    public static let maxInFlightFrames = 3
    public static let defaultBackgroundGray: Float = 0.0
    private static let computeThreadgroupWidth = 16
    private static let computeThreadgroupHeight = 16

    public struct GradingFlags: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let inputIsRGBA       = GradingFlags(rawValue: 1 << 0)
        public static let bypassCST         = GradingFlags(rawValue: 1 << 1)
        public static let inputIsCLog3      = GradingFlags(rawValue: 1 << 2)
        public static let inputIsCLog2      = GradingFlags(rawValue: 1 << 3)
        public static let applySoftRollOff  = GradingFlags(rawValue: 1 << 4)
        public static let hasBasicGrade     = GradingFlags(rawValue: 1 << 5)
        public static let clampUnormOutput  = GradingFlags(rawValue: 1 << 6)
    }

    private struct MobileGradingUniforms {
        var ycbcrToRGB: simd_float3x3
        var gamutMatrix: simd_float3x3
        var ycbcrParams0: SIMD4<Float>
        var ycbcrParams1: SIMD4<Float>
        var primaryBasic0: SIMD4<Float>
        var primaryBasic1: SIMD4<Float>
        var flags: UInt32
        var rotationQuarterTurns: UInt32
        var isMirrored: UInt32
        var bypassGrading: UInt32
    }

    private struct MobileViewportDisplayUniforms {
        var displayMatrix: simd_float3x3
        var rectTransform: SIMD4<Float>
        var backgroundColor: SIMD4<Float>
    }

    private struct RenderState: @unchecked Sendable {
        var orientation: VideoDisplayOrientation = .upright
        var grade: MobileGradeConfiguration = .default
        var isBypassingGrading: Bool = false
        var backgroundGray: Float = MobileVideoMetalRenderer.defaultBackgroundGray
        var lastPixelBuffer: CVPixelBuffer?
        var lastPresentationTime: CMTime = .invalid
    }

    private final class RetainedFrameObjects: @unchecked Sendable {
        let objects: [AnyObject]
        init(_ objects: [AnyObject]) { self.objects = objects }
    }

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let shaderLibrary: MobileShaderLibrary

    private let inFlightSemaphore = DispatchSemaphore(value: MobileVideoMetalRenderer.maxInFlightFrames)
    private let renderQueue = DispatchQueue(label: "com.veyo.mobile.metal", qos: .userInteractive)
    private var textureCache: CVMetalTextureCache?
    private let dummyChromaTexture: MTLTexture

    /// Owned by main thread (`MTKViewDelegate` `draw(in:)`).
    private var gradedTexture: MTLTexture?
    private var drawFrameCounter: Int = 0
    private weak var attachedView: MTKView?
    private let stateLock = OSAllocatedUnfairLock<RenderState>(initialState: RenderState())

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else {
            throw VideoEngineError.metalUnavailable
        }
        self.device = device
        self.commandQueue = queue
        self.shaderLibrary = try MobileShaderLibrary.shared(for: device)
        self.dummyChromaTexture = try Self.makeDummyChromaTexture(device: device)

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else {
            throw VideoEngineError.textureCacheCreationFailed(status)
        }
        self.textureCache = cache
        super.init()
    }

    deinit {
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    // MARK: - MTKView Attachment & State Updates

    @MainActor
    public func attach(to view: MTKView) {
        view.device = device
        view.colorPixelFormat = .rgba16Float
        view.framebufferOnly = false
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.pixelFormat = .rgba16Float
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            metalLayer.isOpaque = true
        }
        view.delegate = self
        attachedView = view
        markViewNeedsDisplay(view)
    }

    public func updateOrientation(_ orientation: VideoDisplayOrientation) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.orientation != orientation else { return false }
            state.orientation = orientation
            return true
        }
        if changed { requestRedraw() }
    }

    public func updateGrade(_ grade: MobileGradeConfiguration) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.grade != grade else { return false }
            state.grade = grade
            return true
        }
        if changed { requestRedraw() }
    }

    public func updateBypassGrading(_ bypass: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.isBypassingGrading != bypass else { return false }
            state.isBypassingGrading = bypass
            return true
        }
        if changed { requestRedraw() }
    }

    public func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = pixelBuffer
            state.lastPresentationTime = presentationTime
        }
        requestRedraw()
    }

    public func clearFrameAndFlushCache() {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = nil
            state.lastPresentationTime = .invalid
        }
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        requestRedraw()
    }

    private func requestRedraw() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                markViewNeedsDisplay(attachedView)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.markViewNeedsDisplay(self?.attachedView)
            }
        }
    }

    @MainActor
    private func markViewNeedsDisplay(_ view: MTKView?) {
        guard let view else { return }
        #if canImport(UIKit)
        view.draw()
        #else
        view.needsDisplay = true
        #endif
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        markViewNeedsDisplay(view)
    }

    public func draw(in view: MTKView) {
        guard view.drawableSize.width >= 1,
              view.drawableSize.height >= 1 else {
            return
        }
        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            return
        }

        let snapshot = stateLock.withLockUnchecked { $0 }
        guard let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            inFlightSemaphore.signal()
            return
        }
        commandBuffer.label = "VeyoMobile.LiveFrame"

        var retainedObjects: [AnyObject] = []

        if let pixelBuffer = snapshot.lastPixelBuffer,
           let cache = textureCache,
           let descriptor = VideoPixelFormatDescriptor.descriptor(for: CVPixelBufferGetPixelFormatType(pixelBuffer)),
           let bound = try? bindInputTextures(pixelBuffer: pixelBuffer, descriptor: descriptor, cache: cache) {
            retainedObjects = bound.retained
            let outDims = snapshot.orientation.displayDimensions(forWidth: bound.srcWidth, height: bound.srcHeight)
            if let graded = ensureGradedTexture(width: outDims.width, height: outDims.height) {
                var uniforms = makeGradingUniforms(
                    pixelBuffer: pixelBuffer,
                    descriptor: descriptor,
                    grade: snapshot.grade,
                    orientation: snapshot.orientation,
                    bypassGrading: snapshot.isBypassingGrading,
                    clampUnormOutput: false
                )
                encodeGradingPass(
                    commandBuffer: commandBuffer,
                    lumaTexture: bound.lumaTexture,
                    chromaTexture: bound.chromaTexture,
                    outputTexture: graded,
                    uniforms: &uniforms
                )
                let aspect = CGFloat(outDims.width) / CGFloat(max(1, outDims.height))
                encodeDisplayPass(
                    commandBuffer: commandBuffer,
                    gradedTexture: graded,
                    targetTexture: drawable.texture,
                    contentAspect: aspect,
                    backgroundGray: snapshot.backgroundGray
                )
            } else {
                encodeClearPass(commandBuffer: commandBuffer, targetTexture: drawable.texture, backgroundGray: snapshot.backgroundGray)
            }
        } else {
            encodeClearPass(commandBuffer: commandBuffer, targetTexture: drawable.texture, backgroundGray: snapshot.backgroundGray)
        }

        commandBuffer.present(drawable)
        let semaphore = inFlightSemaphore
        let retained = RetainedFrameObjects(retainedObjects)
        commandBuffer.addCompletedHandler { _ in
            _ = retained.objects
            semaphore.signal()
        }
        commandBuffer.commit()

        drawFrameCounter &+= 1
        if drawFrameCounter % 30 == 0, let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    // MARK: - Headless Offscreen Grading & Export

    /// Headless GPU grading entry point for unit tests (zero-copy `CVPixelBuffer` -> `.rgba16Float` `MTLTexture`).
    public func gradePixelBufferOffscreen(
        _ pixelBuffer: CVPixelBuffer,
        grade: MobileGradeConfiguration,
        orientation: VideoDisplayOrientation = .upright,
        clampUnormOutput: Bool = false
    ) throws -> MTLTexture {
        try renderQueue.sync {
            guard let cache = textureCache else {
                throw VideoEngineError.pipelineCreationFailed("CVMetalTextureCache unavailable.")
            }
            let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
            guard let descriptor = VideoPixelFormatDescriptor.descriptor(for: pixelFormat) else {
                throw VideoEngineError.unsupportedPixelFormat(pixelFormat)
            }

            let bound = try bindInputTextures(pixelBuffer: pixelBuffer, descriptor: descriptor, cache: cache)
            let outDims = orientation.displayDimensions(forWidth: bound.srcWidth, height: bound.srcHeight)

            let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: max(1, outDims.width),
                height: max(1, outDims.height),
                mipmapped: false
            )
            outDesc.usage = [.shaderRead, .shaderWrite]
            outDesc.storageMode = .shared
            guard let outTexture = device.makeTexture(descriptor: outDesc) else {
                throw VideoEngineError.pipelineCreationFailed("Failed to allocate offscreen .rgba16Float texture.")
            }
            outTexture.label = "VeyoMobile.OffscreenGraded"

            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }

            var uniforms = makeGradingUniforms(
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                grade: grade,
                orientation: orientation,
                bypassGrading: false,
                clampUnormOutput: clampUnormOutput
            )
            encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                outputTexture: outTexture,
                uniforms: &uniforms
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            _ = bound.retained
            return outTexture
        }
    }

    /// Zero-copy GPU grading from input `CVPixelBuffer` (10-bit/8-bit) into a pooled export `CVPixelBuffer`.
    public func renderPixelBuffer(
        _ inputPixelBuffer: CVPixelBuffer,
        into outputPixelBuffer: CVPixelBuffer,
        outputMetalFormat: MTLPixelFormat = .bgra8Unorm,
        grade: MobileGradeConfiguration,
        orientation: VideoDisplayOrientation = .upright,
        clampUnormOutput: Bool = true,
        textureCache overrideCache: CVMetalTextureCache? = nil
    ) throws {
        let executeRender: (CVMetalTextureCache) throws -> Void = { cache in
            let pixelFormat = CVPixelBufferGetPixelFormatType(inputPixelBuffer)
            guard let descriptor = VideoPixelFormatDescriptor.descriptor(for: pixelFormat) else {
                throw VideoEngineError.unsupportedPixelFormat(pixelFormat)
            }

            let bound = try self.bindInputTextures(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                cache: cache
            )

            let outWidth = CVPixelBufferGetWidth(outputPixelBuffer)
            let outHeight = CVPixelBufferGetHeight(outputPixelBuffer)
            var outCVTex: CVMetalTexture?
            let outStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                outputPixelBuffer,
                nil,
                outputMetalFormat,
                max(1, outWidth),
                max(1, outHeight),
                0,
                &outCVTex
            )
            guard outStatus == kCVReturnSuccess,
                  let outCVTex,
                  let outMTL = CVMetalTextureGetTexture(outCVTex) else {
                throw VideoEngineError.textureCacheCreationFailed(outStatus)
            }

            guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }
            commandBuffer.label = "VeyoMobile.ExportGrade"

            var uniforms = self.makeGradingUniforms(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                grade: grade,
                orientation: orientation,
                bypassGrading: false,
                clampUnormOutput: clampUnormOutput
            )

            self.encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                outputTexture: outMTL,
                uniforms: &uniforms
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            _ = bound.retained
            _ = outCVTex
        }

        if let overrideCache {
            try executeRender(overrideCache)
        } else {
            try renderQueue.sync {
                guard let cache = textureCache else {
                    throw VideoEngineError.pipelineCreationFailed("CVMetalTextureCache unavailable.")
                }
                try executeRender(cache)
            }
        }
    }

    // MARK: - Private Metal Helpers

    private struct BoundInputTextures {
        let lumaTexture: MTLTexture
        let chromaTexture: MTLTexture
        let srcWidth: Int
        let srcHeight: Int
        let retained: [AnyObject]
    }

    private func bindInputTextures(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        cache: CVMetalTextureCache
    ) throws -> BoundInputTextures {
        let lumaDims = VideoPixelFormatDescriptor.planeDimensions(of: pixelBuffer, plane: 0)
        guard lumaDims.width > 0, lumaDims.height > 0 else {
            throw VideoEngineError.unsupportedPixelFormat(descriptor.osType)
        }

        var lumaCVTex: CVMetalTexture?
        let lumaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            descriptor.lumaPixelFormat,
            lumaDims.width,
            lumaDims.height,
            0,
            &lumaCVTex
        )
        guard lumaStatus == kCVReturnSuccess,
              let lumaCVTex,
              let lumaMTL = CVMetalTextureGetTexture(lumaCVTex) else {
            throw VideoEngineError.textureCacheCreationFailed(lumaStatus)
        }

        var retained: [AnyObject] = [pixelBuffer, lumaCVTex]
        let chromaMTL: MTLTexture

        if !descriptor.isRGBA, let chromaFormat = descriptor.chromaPixelFormat {
            let chromaDims = VideoPixelFormatDescriptor.planeDimensions(of: pixelBuffer, plane: 1)
            var chromaCVTex: CVMetalTexture?
            let chromaStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                pixelBuffer,
                nil,
                chromaFormat,
                chromaDims.width,
                chromaDims.height,
                1,
                &chromaCVTex
            )
            guard chromaStatus == kCVReturnSuccess,
                  let chromaCVTex,
                  let resolvedChroma = CVMetalTextureGetTexture(chromaCVTex) else {
                throw VideoEngineError.textureCacheCreationFailed(chromaStatus)
            }
            retained.append(chromaCVTex)
            chromaMTL = resolvedChroma
        } else {
            chromaMTL = dummyChromaTexture
        }

        return BoundInputTextures(
            lumaTexture: lumaMTL,
            chromaTexture: chromaMTL,
            srcWidth: lumaDims.width,
            srcHeight: lumaDims.height,
            retained: retained
        )
    }

    private func ensureGradedTexture(width: Int, height: Int) -> MTLTexture? {
        let safeW = max(1, width)
        let safeH = max(1, height)
        if let existing = gradedTexture, existing.width == safeW, existing.height == safeH {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: safeW,
            height: safeH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let created = device.makeTexture(descriptor: desc)
        created?.label = "VeyoMobile.GradedFrame"
        gradedTexture = created
        return created
    }

    private func makeGradingUniforms(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        grade: MobileGradeConfiguration,
        orientation: VideoDisplayOrientation,
        bypassGrading: Bool,
        clampUnormOutput: Bool
    ) -> MobileGradingUniforms {
        let hasBasic = !grade.basic.isDefault
        var flags: GradingFlags = []
        if descriptor.isRGBA {
            flags.insert(.inputIsRGBA)
        }
        if grade.inputProfile == .off && (!hasBasic || bypassGrading) {
            flags.insert(.bypassCST)
        }
        if hasBasic {
            flags.insert(.hasBasicGrade)
        }
        switch grade.inputProfile {
        case .canonLog3ToRec709:
            flags.insert(.inputIsCLog3)
        case .canonLog2ToRec709:
            flags.insert(.inputIsCLog2)
        case .off:
            break
        }
        if grade.inputProfile.isLog && grade.toneMapping == .softRollOff {
            flags.insert(.applySoftRollOff)
        }
        if clampUnormOutput {
            flags.insert(.clampUnormOutput)
        }

        let ycbcrToRGB: simd_float3x3
        let ycbcrParams0: SIMD4<Float>
        let ycbcrParams1: SIMD4<Float>

        if descriptor.isRGBA {
            ycbcrToRGB = matrix_identity_float3x3
            ycbcrParams0 = .zero
            ycbcrParams1 = SIMD4<Float>(1, 1, 0, 0)
        } else {
            let luma = VideoPixelFormatDescriptor.lumaCoefficients(
                for: pixelBuffer,
                inputProfile: grade.inputProfile
            )
            ycbcrToRGB = ColorScience.toFloat3x3(ColorScience.ycbcrToRGBMatrix(luma))
            let q = descriptor.quantization
            ycbcrParams0 = SIMD4<Float>(
                Float(q.codeScale),
                Float(q.lumaOffset),
                Float(q.lumaRange),
                Float(q.chromaOffset)
            )
            ycbcrParams1 = SIMD4<Float>(
                Float(q.chromaRange),
                Float(q.legalToCodeScale),
                Float(q.legalToCodeOffset),
                0
            )
        }

        let gamutMatrix = ColorScience.toFloat3x3(
            ColorScience.gamutMatrix(
                from: ColorScience.inputPrimaries(for: grade.inputProfile),
                to: ColorScience.rec709Primaries
            )
        )

        let p = grade.basic
        let primaryBasic0 = SIMD4<Float>(
            Float(p.exposure),
            Float(p.contrast / 100.0),
            Float(p.highlights / 100.0),
            Float(p.shadows / 100.0)
        )
        let primaryBasic1 = SIMD4<Float>(
            Float(p.temperature / 100.0),
            Float(p.tint / 100.0),
            Float(1.0 + p.saturation / 100.0),
            0
        )

        return MobileGradingUniforms(
            ycbcrToRGB: ycbcrToRGB,
            gamutMatrix: gamutMatrix,
            ycbcrParams0: ycbcrParams0,
            ycbcrParams1: ycbcrParams1,
            primaryBasic0: primaryBasic0,
            primaryBasic1: primaryBasic1,
            flags: flags.rawValue,
            rotationQuarterTurns: UInt32(orientation.quarterTurns),
            isMirrored: orientation.isMirrored ? 1 : 0,
            bypassGrading: bypassGrading ? 1 : 0
        )
    }

    private func encodeGradingPass(
        commandBuffer: MTLCommandBuffer,
        lumaTexture: MTLTexture,
        chromaTexture: MTLTexture,
        outputTexture: MTLTexture,
        uniforms: inout MobileGradingUniforms
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "VeyoMobile.Grade"
        encoder.setComputePipelineState(shaderLibrary.gradingPipeline)
        encoder.setTexture(lumaTexture, index: 0)
        encoder.setTexture(chromaTexture, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<MobileGradingUniforms>.stride, index: 0)

        let threadsPerGroup = MTLSize(
            width: Self.computeThreadgroupWidth,
            height: Self.computeThreadgroupHeight,
            depth: 1
        )
        let threadsPerGrid = MTLSize(
            width: outputTexture.width,
            height: outputTexture.height,
            depth: 1
        )
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }

    private func encodeDisplayPass(
        commandBuffer: MTLCommandBuffer,
        gradedTexture: MTLTexture,
        targetTexture: MTLTexture,
        contentAspect: CGFloat,
        backgroundGray: Float
    ) {
        let drawableWidth = max(1, targetTexture.width)
        let drawableHeight = max(1, targetTexture.height)
        let ndc = VideoDisplayOrientation.aspectFitNDCTransform(
            viewportSize: CGSize(width: drawableWidth, height: drawableHeight),
            contentAspect: contentAspect
        )

        let linearBgDouble = ColorScience.SRGBTransfer.decode(Double(max(0, backgroundGray)))
        let linearBg = Float(linearBgDouble)
        let displayMatrix = ColorScience.toFloat3x3(
            ColorScience.gamutMatrix(
                from: ColorScience.rec709Primaries,
                to: ColorScience.displayP3Primaries
            )
        )

        var uniforms = MobileViewportDisplayUniforms(
            displayMatrix: displayMatrix,
            rectTransform: SIMD4<Float>(ndc.scaleX, ndc.scaleY, ndc.offsetX, ndc.offsetY),
            backgroundColor: SIMD4<Float>(linearBg, linearBg, linearBg, 1.0)
        )

        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = targetTexture
        renderPass.colorAttachments[0].loadAction = .clear
        renderPass.colorAttachments[0].clearColor = MTLClearColor(
            red: linearBgDouble,
            green: linearBgDouble,
            blue: linearBgDouble,
            alpha: 1.0
        )
        renderPass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else { return }
        encoder.label = "VeyoMobile.Display"
        encoder.setRenderPipelineState(shaderLibrary.displayPipeline)
        encoder.setViewport(MTLViewport(
            originX: 0,
            originY: 0,
            width: Double(drawableWidth),
            height: Double(drawableHeight),
            znear: 0,
            zfar: 1
        ))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<MobileViewportDisplayUniforms>.stride, index: 0)
        encoder.setFragmentTexture(gradedTexture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MobileViewportDisplayUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodeClearPass(
        commandBuffer: MTLCommandBuffer,
        targetTexture: MTLTexture,
        backgroundGray: Float
    ) {
        let linearBg = ColorScience.SRGBTransfer.decode(Double(max(0, backgroundGray)))
        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = targetTexture
        renderPass.colorAttachments[0].loadAction = .clear
        renderPass.colorAttachments[0].clearColor = MTLClearColor(
            red: linearBg,
            green: linearBg,
            blue: linearBg,
            alpha: 1.0
        )
        renderPass.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) {
            encoder.label = "VeyoMobile.Clear"
            encoder.endEncoding()
        }
    }

    private static func makeDummyChromaTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Failed to allocate dummy chroma texture.")
        }
        var zeroPixel: [UInt16] = [32768, 32768]
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &zeroPixel,
            bytesPerRow: MemoryLayout<UInt16>.stride * 2
        )
        return texture
    }
}
