import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Metal
import MetalKit
import os
import QuartzCore
import simd
import VeyoMobileCore

/// Reserved CoreML video AI denoise plugin protocol (for future neural video denoise weights).
public protocol VideoAIDenoiseModelProvider: Sendable {
    var modelName: String { get }
    var modelVersion: String { get }
    func denoiseFrame(_ pixelBuffer: CVPixelBuffer, settings: VideoDenoiseSettings) -> CVPixelBuffer?
}

/// Global registry for optional external CoreML video AI denoise models.
public final class VideoAIDenoiseModelRegistry: @unchecked Sendable {
    public static let shared = VideoAIDenoiseModelRegistry()
    private let lock = OSAllocatedUnfairLock<(any VideoAIDenoiseModelProvider)?>(initialState: nil)

    private init() {}

    public func register(_ provider: (any VideoAIDenoiseModelProvider)?) {
        lock.withLockUnchecked { $0 = provider }
    }

    public var activeProvider: (any VideoAIDenoiseModelProvider)? {
        lock.withLockUnchecked { $0 }
    }

    public var slotStatus: AIDenoiseCoreMLSlotStatus {
        if let provider = activeProvider {
            return .ready(modelName: provider.modelName, version: provider.modelVersion)
        }
        return .unconfigured
    }
}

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
        public static let inputIsAppleLog   = GradingFlags(rawValue: 1 << 7)
        public static let hasCustomLUT               = GradingFlags(rawValue: 1 << 8)
        public static let hasBuiltInLook             = GradingFlags(rawValue: 1 << 9)
        public static let hasToneCurve               = GradingFlags(rawValue: 1 << 10)
        public static let hasColorMixer              = GradingFlags(rawValue: 1 << 11)
        public static let hasPointColor              = GradingFlags(rawValue: 1 << 12)
        public static let visualizePointColorRange = GradingFlags(rawValue: 1 << 13)
        public static let hasEffects                 = GradingFlags(rawValue: 1 << 14)
        public static let hasDenoise                 = GradingFlags(rawValue: 1 << 15)
        public static let hasPrevFrame               = GradingFlags(rawValue: 1 << 16)
        public static let hasVideoMask               = GradingFlags(rawValue: 1 << 17)
        public static let visualizeVideoMask         = GradingFlags(rawValue: 1 << 18)
        public static let inputIsDJIDLogM            = GradingFlags(rawValue: 1 << 19)
        public static let inputIsDJIHLG              = GradingFlags(rawValue: 1 << 20)
    }

    private typealias Float4x8Tuple = (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )

    private struct MobileGradingUniforms {
        var ycbcrToRGB: simd_float3x3
        var gamutMatrix: simd_float3x3
        var ycbcrParams0: SIMD4<Float>
        var ycbcrParams1: SIMD4<Float>
        var primaryBasic0: SIMD4<Float>
        var primaryBasic1: SIMD4<Float>
        var primaryBasic2: SIMD4<Float>
        var primaryBasic3: SIMD4<Float>
        var lutDomainMin: SIMD4<Float>
        var lutDomainMax: SIMD4<Float>
        var denoiseParams: SIMD4<Float>
        var flags: UInt32
        var rotationQuarterTurns: UInt32
        var isMirrored: UInt32
        var bypassGrading: UInt32
        var builtInLookIndex: UInt32
        var lutSize: UInt32
        var lutIntensity: Float
        var toneCurveRefineSat: Float
        var pointColorCount: UInt32
        var selectedPointColorIndex: Int32
        var reserved0: UInt32
        var reserved1: UInt32
        var hslBands: Float4x8Tuple
        var pointColorSamples: Float4x8Tuple
        var pointColorShifts: Float4x8Tuple
        var maskTransform0: SIMD4<Float>
        var maskTransform1: SIMD4<Float>
        var maskBoxBounds: SIMD4<Float>
        var maskBasic0: SIMD4<Float>
        var maskBasic1: SIMD4<Float>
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
        var isVisualizingPointColorRange: Bool = false
        var selectedPointColorIndex: Int32 = -1
        var isVisualizingVideoMask: Bool = false
        var selectedVideoMaskID: UUID? = nil
        var backgroundGray: Float = MobileVideoMetalRenderer.defaultBackgroundGray
        var lastPixelBuffer: CVPixelBuffer?
        var lastPresentationTime: CMTime = .invalid
    }

    private final class ToneCurveTextureCache: @unchecked Sendable {
        private struct CacheState: @unchecked Sendable {
            var settings: ToneCurveSettings?
            var texture: MTLTexture?
        }

        private let device: MTLDevice
        private let lock = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())
        let dummyTexture: MTLTexture

        init(device: MTLDevice) throws {
            self.device = device
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float,
                width: 1,
                height: 1,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            guard let dummy = device.makeTexture(descriptor: desc) else {
                throw VideoEngineError.pipelineCreationFailed("Failed to allocate dummy tone curve texture.")
            }
            var identity: [Float] = [0, 0, 0, 0]
            dummy.replace(
                region: MTLRegionMake2D(0, 0, 1, 1),
                mipmapLevel: 0,
                withBytes: &identity,
                bytesPerRow: MemoryLayout<Float>.stride * 4
            )
            self.dummyTexture = dummy
        }

        func texture(for settings: ToneCurveSettings) -> MTLTexture {
            lock.withLockUnchecked { state in
                if let existing = state.texture, state.settings == settings {
                    return existing
                }
                let tex: MTLTexture
                if let existing = state.texture {
                    tex = existing
                } else {
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: .rgba32Float,
                        width: 256,
                        height: 1,
                        mipmapped: false
                    )
                    desc.usage = [.shaderRead]
                    guard let created = device.makeTexture(descriptor: desc) else {
                        return dummyTexture
                    }
                    created.label = "VeyoMobile.ToneCurveLUT"
                    tex = created
                }

                let redSamples = Self.sampleChannel(settings.red)
                let greenSamples = Self.sampleChannel(settings.green)
                let blueSamples = Self.sampleChannel(settings.blue)
                let rgbSamples = Self.sampleChannel(settings.rgb)

                var buffer = [Float](repeating: 0, count: 256 * 4)
                for i in 0..<256 {
                    let base = i * 4
                    buffer[base + 0] = redSamples[i]
                    buffer[base + 1] = greenSamples[i]
                    buffer[base + 2] = blueSamples[i]
                    buffer[base + 3] = rgbSamples[i]
                }
                buffer.withUnsafeBytes { rawPtr in
                    if let baseAddress = rawPtr.baseAddress {
                        tex.replace(
                            region: MTLRegionMake2D(0, 0, 256, 1),
                            mipmapLevel: 0,
                            withBytes: baseAddress,
                            bytesPerRow: MemoryLayout<Float>.stride * 4 * 256
                        )
                    }
                }
                state.settings = settings
                state.texture = tex
                return tex
            }
        }

        private static func sampleChannel(_ rawPoints: [ToneCurvePoint]) -> [Float] {
            let pts = rawPoints.sorted { $0.x < $1.x }
            let n = pts.count
            guard n >= 2 else {
                return (0..<256).map { Float($0) / 255.0 }
            }

            var secants = [Double](repeating: 0, count: n - 1)
            for i in 0..<(n - 1) {
                let dx = max(pts[i + 1].x - pts[i].x, 1e-6)
                secants[i] = (pts[i + 1].y - pts[i].y) / dx
            }

            var tangents = [Double](repeating: 0, count: n)
            tangents[0] = secants[0]
            tangents[n - 1] = secants[n - 2]
            if n > 2 {
                for i in 1..<(n - 1) {
                    if secants[i - 1] * secants[i] <= 0 {
                        tangents[i] = 0
                    } else {
                        tangents[i] = 0.5 * (secants[i - 1] + secants[i])
                    }
                }
            }

            for i in 0..<(n - 1) {
                let d = secants[i]
                if abs(d) < 1e-7 {
                    tangents[i] = 0
                    tangents[i + 1] = 0
                } else {
                    let a = tangents[i] / d
                    let b = tangents[i + 1] / d
                    let r2 = a * a + b * b
                    if r2 > 9.0 {
                        let tau = 3.0 / sqrt(r2)
                        tangents[i] = tau * a * d
                        tangents[i + 1] = tau * b * d
                    }
                }
            }

            var result = [Float](repeating: 0, count: 256)
            var seg = 0
            for idx in 0..<256 {
                let x = Double(idx) / 255.0
                if x <= pts[0].x {
                    result[idx] = Float(min(max(pts[0].y, 0.0), 1.0))
                    continue
                }
                if x >= pts[n - 1].x {
                    result[idx] = Float(min(max(pts[n - 1].y, 0.0), 1.0))
                    continue
                }
                while seg + 1 < n - 1 && x > pts[seg + 1].x {
                    seg += 1
                }
                let h = max(pts[seg + 1].x - pts[seg].x, 1e-6)
                let t = min(max((x - pts[seg].x) / h, 0.0), 1.0)
                let t2 = t * t
                let t3 = t2 * t
                let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
                let h10 = t3 - 2.0 * t2 + t
                let h01 = -2.0 * t3 + 3.0 * t2
                let h11 = t3 - t2
                let y = h00 * pts[seg].y + h10 * h * tangents[seg] + h01 * pts[seg + 1].y + h11 * h * tangents[seg + 1]
                result[idx] = Float(min(max(y, 0.0), 1.0))
            }
            return result
        }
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
    private let dummyPrevFrameTexture: MTLTexture
    private let dummyMaskTexture: MTLTexture
    private struct MaskTextureCacheState: @unchecked Sendable {
        var textures: [UUID: MTLTexture] = [:]
    }
    private let maskTextureLock = OSAllocatedUnfairLock(initialState: MaskTextureCacheState())
    private let lutCache: MetalLUTTextureCache
    private let liveToneCurveCache: ToneCurveTextureCache
    private let exportToneCurveCache: ToneCurveTextureCache

    /// Owned by main thread (`MTKViewDelegate` `draw(in:)`).
    private var gradedTexture: MTLTexture?
    private var prevGradedTexture: MTLTexture?
    private var lastTemporalPTS: CMTime = .invalid
    private var drawFrameCounter: Int = 0
    private var customLUTRetryCount: Int = 0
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
        self.dummyPrevFrameTexture = try Self.makeDummyPrevFrameTexture(device: device)
        self.dummyMaskTexture = try Self.makeDummyMaskTexture(device: device)
        self.lutCache = try MetalLUTTextureCache(device: device)
        self.liveToneCurveCache = try ToneCurveTextureCache(device: device)
        self.exportToneCurveCache = try ToneCurveTextureCache(device: device)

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
        view.enableSetNeedsDisplay = true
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
        stateLock.withLockUnchecked { state in
            state.grade = grade
        }
        requestRedraw()
    }

    public func forceRedraw() {
        requestRedraw()
    }

    public func updateBypassGrading(_ bypass: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.isBypassingGrading != bypass else { return false }
            state.isBypassingGrading = bypass
            return true
        }
        if changed { requestRedraw() }
    }

    public func updatePointColorVisualization(enabled: Bool, selectedIndex: Int) {
        let clampedIdx: Int32 = (selectedIndex >= 0 && selectedIndex < PhotoPointColorSettings.maxSwatches)
            ? Int32(selectedIndex)
            : -1
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.isVisualizingPointColorRange != enabled || state.selectedPointColorIndex != clampedIdx else {
                return false
            }
            state.isVisualizingPointColorRange = enabled
            state.selectedPointColorIndex = clampedIdx
            return true
        }
        if changed { requestRedraw() }
    }

    public func updateVideoMaskOverlay(enabled: Bool, selectedMaskID: UUID?) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.isVisualizingVideoMask != enabled || state.selectedVideoMaskID != selectedMaskID else {
                return false
            }
            state.isVisualizingVideoMask = enabled
            state.selectedVideoMaskID = selectedMaskID
            return true
        }
        if changed { requestRedraw() }
    }

    public func updateVideoMaskTexture(maskID: UUID, cgImage: CGImage) {
        let width = max(1, cgImage.width)
        let height = max(1, cgImage.height)
        var bytes = [UInt8](repeating: 0, count: width * height)
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return }
        texture.label = "VeyoMobile.VideoMask.\(maskID.uuidString.prefix(6))"
        bytes.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width
                )
            }
        }
        maskTextureLock.withLockUnchecked { state in
            state.textures[maskID] = texture
        }
        requestRedraw()
    }

    public func removeVideoMaskTexture(maskID: UUID) {
        _ = maskTextureLock.withLockUnchecked { state in
            state.textures.removeValue(forKey: maskID)
        }
        requestRedraw()
    }

    public func clearAllVideoMaskTextures() {
        maskTextureLock.withLockUnchecked { state in
            state.textures.removeAll()
        }
        requestRedraw()
    }

    public func hasVideoMaskTexture(maskID: UUID) -> Bool {
        maskTextureLock.withLockUnchecked { $0.textures[maskID] != nil }
    }

    /// Captures the currently paused/active video frame as a graded sRGB `CGImage` for Point Color eyedropper sampling.
    public func captureCurrentFrameForColorSampling() -> (cgImage: CGImage, aspect: CGFloat)? {
        let snapshot = stateLock.withLockUnchecked { $0 }
        guard let pixelBuffer = snapshot.lastPixelBuffer else { return nil }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let outDims = snapshot.orientation.displayDimensions(forWidth: srcW, height: srcH)
        let width = max(1, outDims.width)
        let height = max(1, outDims.height)

        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var outPB: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &outPB
        )
        guard status == kCVReturnSuccess, let outPB else { return nil }

        do {
            try renderPixelBuffer(
                pixelBuffer,
                into: outPB,
                outputMetalFormat: .bgra8Unorm,
                grade: snapshot.grade,
                orientation: snapshot.orientation,
                clampUnormOutput: true
            )
        } catch {
            return nil
        }

        CVPixelBufferLockBaseAddress(outPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outPB, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(outPB) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(outPB)
        let totalBytes = bytesPerRow * height
        let copiedData = Data(bytes: baseAddress, count: totalBytes) as CFData
        guard let provider = CGDataProvider(data: copiedData) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }
        let aspect = CGFloat(width) / CGFloat(height)
        return (cgImage, aspect)
    }

    /// Renders the currently active video frame downscaled with an arbitrary grade configuration
    /// for live video filter thumbnail previews.
    public func renderFilterThumbnailCGImage(
        for grade: MobileGradeConfiguration,
        maxLongEdge: Int = 160
    ) -> CGImage? {
        let snapshot = stateLock.withLockUnchecked { $0 }
        guard let pixelBuffer = snapshot.lastPixelBuffer else { return nil }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let outDims = snapshot.orientation.displayDimensions(forWidth: srcW, height: srcH)
        let fullW = max(1, outDims.width)
        let fullH = max(1, outDims.height)
        let longEdge = max(fullW, fullH)
        let scale = min(1.0, Double(max(32, maxLongEdge)) / Double(longEdge))
        let width = max(2, Int((Double(fullW) * scale).rounded()) & ~1)
        let height = max(2, Int((Double(fullH) * scale).rounded()) & ~1)

        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var outPB: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &outPB
        )
        guard status == kCVReturnSuccess, let outPB else { return nil }

        do {
            try renderPixelBuffer(
                pixelBuffer,
                into: outPB,
                outputMetalFormat: .bgra8Unorm,
                grade: grade,
                orientation: snapshot.orientation,
                clampUnormOutput: true
            )
        } catch {
            return nil
        }

        CVPixelBufferLockBaseAddress(outPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outPB, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(outPB) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(outPB)
        let totalBytes = bytesPerRow * height
        let copiedData = Data(bytes: baseAddress, count: totalBytes) as CFData
        guard let provider = CGDataProvider(data: copiedData) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Computes a normalized Rec.709 luminance histogram (default 64 bins) for the active graded video frame.
    public func computeCurrentFrameLuminanceHistogram(bins: Int = 64) -> [Float] {
        let binCount = max(8, bins)
        let snapshot = stateLock.withLockUnchecked { $0 }
        guard let pixelBuffer = snapshot.lastPixelBuffer else { return [] }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let outDims = snapshot.orientation.displayDimensions(forWidth: srcW, height: srcH)
        let fullW = max(1, outDims.width)
        let fullH = max(1, outDims.height)
        let longEdge = max(fullW, fullH)
        let scale = min(1.0, 160.0 / Double(longEdge))
        let width = max(2, Int((Double(fullW) * scale).rounded()) & ~1)
        let height = max(2, Int((Double(fullH) * scale).rounded()) & ~1)

        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var outPB: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &outPB
        )
        guard status == kCVReturnSuccess, let outPB else { return [] }

        do {
            try renderPixelBuffer(
                pixelBuffer,
                into: outPB,
                outputMetalFormat: .bgra8Unorm,
                grade: snapshot.grade,
                orientation: snapshot.orientation,
                clampUnormOutput: true
            )
        } catch {
            return []
        }

        CVPixelBufferLockBaseAddress(outPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outPB, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(outPB) else { return [] }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(outPB)
        let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)

        var counts = [Int](repeating: 0, count: binCount)
        let binScale = Double(binCount - 1) / 255.0
        for y in 0..<height {
            let row = ptr + y * bytesPerRow
            for x in 0..<width {
                let offset = x * 4
                let b = Double(row[offset + 0])
                let g = Double(row[offset + 1])
                let r = Double(row[offset + 2])
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let idx = min(binCount - 1, max(0, Int((luma * binScale).rounded())))
                counts[idx] += 1
            }
        }
        let maxCount = max(1, counts.max() ?? 1)
        return counts.map { Float($0) / Float(maxCount) }
    }

    public func preloadCustomLUT(id: String) {
        lutCache.preload(presetID: id)
        requestRedraw()
    }

    public func evictCachedLUT(id: String) {
        lutCache.evict(presetID: id)
    }

    public func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = pixelBuffer
            state.lastPresentationTime = presentationTime
        }
        requestRedraw()
    }

    /// Estimates luminance and chroma noise on the currently displayed video frame using a
    /// 3x3 Laplacian MAD estimator and returns recommended Video AI Denoise settings.
    public func analyzeCurrentFrameNoise() -> VideoNoiseAnalysis? {
        let snapshot = stateLock.withLockUnchecked { $0 }
        guard let pixelBuffer = snapshot.lastPixelBuffer else { return nil }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let outDims = snapshot.orientation.displayDimensions(forWidth: srcW, height: srcH)
        let fullW = max(1, outDims.width)
        let fullH = max(1, outDims.height)
        let longEdge = max(fullW, fullH)
        let scale = min(1.0, 320.0 / Double(longEdge))
        let width = max(8, Int((Double(fullW) * scale).rounded()) & ~1)
        let height = max(8, Int((Double(fullH) * scale).rounded()) & ~1)

        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var outPB: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &outPB
        )
        guard status == kCVReturnSuccess, let outPB else { return nil }

        var probeGrade = snapshot.grade
        probeGrade.denoise = .default
        do {
            try renderPixelBuffer(
                pixelBuffer,
                into: outPB,
                outputMetalFormat: .bgra8Unorm,
                grade: probeGrade,
                orientation: snapshot.orientation,
                clampUnormOutput: true
            )
        } catch {
            return nil
        }

        CVPixelBufferLockBaseAddress(outPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outPB, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(outPB) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(outPB)
        let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)

        var lumaRes: [Double] = []
        var chromaRes: [Double] = []
        lumaRes.reserveCapacity((width / 2) * (height / 2))
        chromaRes.reserveCapacity((width / 2) * (height / 2))

        @inline(__always) func sampleYCC(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let off = y * bytesPerRow + x * 4
            let b = Double(ptr[off + 0]) / 255.0
            let g = Double(ptr[off + 1]) / 255.0
            let r = Double(ptr[off + 2]) / 255.0
            let yv = 0.2126 * r + 0.7152 * g + 0.0722 * b
            return (yv, b - yv, r - yv)
        }

        for y in stride(from: 1, to: height - 1, by: 2) {
            for x in stride(from: 1, to: width - 1, by: 2) {
                let c = sampleYCC(x, y)
                let l = sampleYCC(x - 1, y)
                let r = sampleYCC(x + 1, y)
                let u = sampleYCC(x, y - 1)
                let d = sampleYCC(x, y + 1)
                let edge = abs(l.0 - r.0) + abs(u.0 - d.0)
                if edge > 0.18 { continue }
                let lapY = abs(4.0 * c.0 - l.0 - r.0 - u.0 - d.0)
                let lapCb = abs(4.0 * c.1 - l.1 - r.1 - u.1 - d.1)
                let lapCr = abs(4.0 * c.2 - l.2 - r.2 - u.2 - d.2)
                lumaRes.append(lapY)
                chromaRes.append(0.5 * (lapCb + lapCr))
            }
        }

        guard !lumaRes.isEmpty else {
            let fallback = VideoDenoiseSettings(isEnabled: true, strength: 30, temporalStrength: 28, chromaStrength: 45, detailPreservation: 65)
            return VideoNoiseAnalysis(lumaNoiseScore: 22.0, chromaNoiseScore: 26.0, severityLabel: "轻度噪点", recommended: fallback)
        }
        lumaRes.sort()
        chromaRes.sort()
        let medY = lumaRes[lumaRes.count / 2]
        let medC = chromaRes[chromaRes.count / 2]
        let sigmaY = (medY / 0.6745) / sqrt(20.0)
        let sigmaC = (medC / 0.6745) / sqrt(20.0)
        let normalized = min(max((sigmaY * 0.68 + sigmaC * 0.32) / 0.055, 0.0), 1.0)
        let lumaScore = min(100.0, max(0.0, (sigmaY / 0.055) * 100.0))
        let chromaScore = min(100.0, max(0.0, (sigmaC / 0.045) * 100.0))

        let severity: String
        if lumaScore < 18.0 {
            severity = "极低噪点"
        } else if lumaScore < 38.0 {
            severity = "轻度噪点"
        } else if lumaScore < 65.0 {
            severity = "中度噪点"
        } else {
            severity = "高感光噪点"
        }

        let recStrength = (18.0 + normalized * 56.0).rounded()
        let recTemporal = (16.0 + normalized * 54.0).rounded()
        let recChroma = (28.0 + min(1.0, sigmaC / 0.045) * 58.0).rounded()
        let recDetail = (78.0 - normalized * 30.0).rounded()

        let recommended = VideoDenoiseSettings(
            isEnabled: true,
            strength: recStrength,
            temporalStrength: recTemporal,
            chromaStrength: recChroma,
            detailPreservation: recDetail,
            engineMode: snapshot.grade.denoise.engineMode
        )
        return VideoNoiseAnalysis(
            lumaNoiseScore: lumaScore,
            chromaNoiseScore: chromaScore,
            severityLabel: severity,
            recommended: recommended
        )
    }

    public func clearFrameAndFlushCache() {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = nil
            state.lastPresentationTime = .invalid
        }
        if Thread.isMainThread {
            prevGradedTexture = nil
            lastTemporalPTS = .invalid
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.prevGradedTexture = nil
                self?.lastTemporalPTS = .invalid
            }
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
        view.setNeedsDisplay()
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
            DispatchQueue.main.async { [weak self, weak view] in
                self?.markViewNeedsDisplay(view)
            }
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
                let wantsTemporal = snapshot.grade.denoise.hasActiveEffect
                    && snapshot.grade.denoise.temporalStrength > 0.001
                    && !snapshot.isBypassingGrading
                let curPTS = snapshot.lastPresentationTime
                let isSequentialAdvance: Bool = {
                    guard curPTS.isValid, lastTemporalPTS.isValid else { return false }
                    let delta = abs(CMTimeGetSeconds(curPTS) - CMTimeGetSeconds(lastTemporalPTS))
                    return delta > 0.001 && delta < 0.25
                }()
                let canUsePrevFrame = wantsTemporal
                    && isSequentialAdvance
                    && prevGradedTexture != nil
                    && prevGradedTexture?.width == outDims.width
                    && prevGradedTexture?.height == outDims.height

                let curTimeSeconds = curPTS.isValid ? CMTimeGetSeconds(curPTS) : 0.0
                var prepared = makeGradingUniforms(
                    pixelBuffer: pixelBuffer,
                    descriptor: descriptor,
                    grade: snapshot.grade,
                    orientation: snapshot.orientation,
                    bypassGrading: snapshot.isBypassingGrading,
                    clampUnormOutput: false,
                    visualizePointColorRange: snapshot.isVisualizingPointColorRange,
                    selectedPointColorIndex: snapshot.selectedPointColorIndex,
                    hasPrevFrame: canUsePrevFrame,
                    frameSeed: UInt32(truncatingIfNeeded: drawFrameCounter),
                    presentationTimeSeconds: curTimeSeconds,
                    visualizeVideoMask: snapshot.isVisualizingVideoMask,
                    selectedVideoMaskID: snapshot.selectedVideoMaskID,
                    toneCurveCache: liveToneCurveCache
                )
                let expectsCustomLUT = snapshot.grade.hasActiveLook
                    && VideoBuiltInLook.from(presetID: snapshot.grade.lookPresetID) == nil
                    && !snapshot.isBypassingGrading
                if expectsCustomLUT && (prepared.uniforms.flags & GradingFlags.hasCustomLUT.rawValue) == 0 {
                    if customLUTRetryCount < 10 {
                        customLUTRetryCount += 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                            self?.requestRedraw()
                        }
                    }
                } else {
                    customLUTRetryCount = 0
                }
                encodeGradingPass(
                    commandBuffer: commandBuffer,
                    lumaTexture: bound.lumaTexture,
                    chromaTexture: bound.chromaTexture,
                    lutTexture: prepared.lutTexture,
                    toneCurveTexture: prepared.toneCurveTexture,
                    prevGradedTexture: canUsePrevFrame ? (prevGradedTexture ?? dummyPrevFrameTexture) : dummyPrevFrameTexture,
                    maskTexture: prepared.maskTexture,
                    outputTexture: graded,
                    uniforms: &prepared.uniforms
                )
                let aspect = CGFloat(outDims.width) / CGFloat(max(1, outDims.height))
                encodeDisplayPass(
                    commandBuffer: commandBuffer,
                    gradedTexture: graded,
                    targetTexture: drawable.texture,
                    contentAspect: aspect,
                    backgroundGray: snapshot.backgroundGray
                )
                if wantsTemporal && curPTS.isValid {
                    let ptsChanged = !lastTemporalPTS.isValid || abs(CMTimeGetSeconds(curPTS) - CMTimeGetSeconds(lastTemporalPTS)) > 0.0005
                    if ptsChanged {
                        let nextPrev = ensurePrevGradedTexture(width: outDims.width, height: outDims.height)
                        if let nextPrev {
                            prevGradedTexture = graded
                            gradedTexture = nextPrev
                        }
                        lastTemporalPTS = curPTS
                    }
                } else if !wantsTemporal {
                    lastTemporalPTS = .invalid
                }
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

            var prepared = makeGradingUniforms(
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                grade: grade,
                orientation: orientation,
                bypassGrading: false,
                clampUnormOutput: clampUnormOutput,
                visualizePointColorRange: false,
                selectedPointColorIndex: -1,
                toneCurveCache: exportToneCurveCache
            )
            encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                lutTexture: prepared.lutTexture,
                toneCurveTexture: prepared.toneCurveTexture,
                prevGradedTexture: dummyPrevFrameTexture,
                maskTexture: prepared.maskTexture,
                outputTexture: outTexture,
                uniforms: &prepared.uniforms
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

            var prepared = self.makeGradingUniforms(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                grade: grade,
                orientation: orientation,
                bypassGrading: false,
                clampUnormOutput: clampUnormOutput,
                visualizePointColorRange: false,
                selectedPointColorIndex: -1,
                toneCurveCache: self.exportToneCurveCache
            )

            self.encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                lutTexture: prepared.lutTexture,
                toneCurveTexture: prepared.toneCurveTexture,
                prevGradedTexture: self.dummyPrevFrameTexture,
                maskTexture: prepared.maskTexture,
                outputTexture: outMTL,
                uniforms: &prepared.uniforms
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

    private func ensurePrevGradedTexture(width: Int, height: Int) -> MTLTexture? {
        let safeW = max(1, width)
        let safeH = max(1, height)
        if let existing = prevGradedTexture, existing.width == safeW, existing.height == safeH {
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
        created?.label = "VeyoMobile.PrevGradedFrame"
        prevGradedTexture = created
        return created
    }

    private func makeGradingUniforms(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        grade: MobileGradeConfiguration,
        orientation: VideoDisplayOrientation,
        bypassGrading: Bool,
        clampUnormOutput: Bool,
        visualizePointColorRange: Bool,
        selectedPointColorIndex: Int32,
        hasPrevFrame: Bool = false,
        frameSeed: UInt32 = 1,
        presentationTimeSeconds: Double = 0.0,
        visualizeVideoMask: Bool = false,
        selectedVideoMaskID: UUID? = nil,
        toneCurveCache: ToneCurveTextureCache
    ) -> (uniforms: MobileGradingUniforms, lutTexture: MTLTexture, toneCurveTexture: MTLTexture, maskTexture: MTLTexture) {
        let hasBasic = !grade.basic.isDefault
        let activeBuiltInLook = grade.hasActiveLook ? VideoBuiltInLook.from(presetID: grade.lookPresetID) : nil
        let resolvedCustomLUT: MetalLUTTextureCache.ResolvedLUT3D? = (grade.hasActiveLook && activeBuiltInLook == nil && !bypassGrading)
            ? lutCache.resolve(presetID: grade.lookPresetID)
            : nil
        let hasActiveLook = (activeBuiltInLook != nil || resolvedCustomLUT != nil)
        let hasToneCurve = grade.toneCurve.isEnabled && !grade.toneCurve.isDefault
        let hasColorMixer = grade.colorMixer.isEnabled && !grade.colorMixer.isDefault
        let activeSwatches = Array(grade.pointColor.swatches.prefix(PhotoPointColorSettings.maxSwatches))
        let hasPointColor = grade.pointColor.isEnabled && !activeSwatches.isEmpty && !grade.pointColor.isDefault
        let hasEffects = !grade.effects.isDefault
        let hasDenoise = grade.denoise.hasActiveEffect
        let shouldVisualizeRange = visualizePointColorRange && !activeSwatches.isEmpty && !bypassGrading

        let activeMask = VideoMaskLayer.activeRenderMask(in: grade.masks, preferredID: selectedVideoMaskID)
        let shouldApplyVideoMask = !bypassGrading && activeMask != nil && (activeMask!.adjustments.hasColorAdjustment || visualizeVideoMask)
        let shouldVisualizeVideoMask = shouldApplyVideoMask && visualizeVideoMask
        let hasAnyColorOp = hasBasic || hasActiveLook || hasToneCurve || hasColorMixer || hasPointColor || hasEffects || hasDenoise || shouldVisualizeRange || shouldApplyVideoMask

        var flags: GradingFlags = []
        if descriptor.isRGBA {
            flags.insert(.inputIsRGBA)
        }
        if grade.inputProfile == .off && (!hasAnyColorOp || bypassGrading) {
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
        case .appleLogToRec709:
            flags.insert(.inputIsAppleLog)
        case .djiDLogMToRec709:
            flags.insert(.inputIsDJIDLogM)
        case .djiHLGToRec709:
            flags.insert(.inputIsDJIHLG)
        case .off:
            break
        }
        if grade.inputProfile.isLog && grade.toneMapping == .softRollOff {
            flags.insert(.applySoftRollOff)
        }
        if clampUnormOutput {
            flags.insert(.clampUnormOutput)
        }
        if resolvedCustomLUT != nil {
            flags.insert(.hasCustomLUT)
        } else if activeBuiltInLook != nil {
            flags.insert(.hasBuiltInLook)
        }
        if hasToneCurve {
            flags.insert(.hasToneCurve)
        }
        if hasColorMixer {
            flags.insert(.hasColorMixer)
        }
        if hasPointColor {
            flags.insert(.hasPointColor)
        }
        if hasEffects {
            flags.insert(.hasEffects)
        }
        if hasDenoise {
            flags.insert(.hasDenoise)
            if hasPrevFrame && grade.denoise.temporalStrength > 0.001 {
                flags.insert(.hasPrevFrame)
            }
        }
        if shouldVisualizeRange {
            flags.insert(.visualizePointColorRange)
        }
        if shouldApplyVideoMask {
            flags.insert(.hasVideoMask)
        }
        if shouldVisualizeVideoMask {
            flags.insert(.visualizeVideoMask)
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
            Float(p.vibrance / 100.0)
        )
        let primaryBasic2 = SIMD4<Float>(
            Float(p.whites / 100.0),
            Float(p.blacks / 100.0),
            Float(p.dehaze / 100.0),
            Float(p.texture / 100.0)
        )
        let primaryBasic3 = SIMD4<Float>(
            Float(p.clarity / 100.0),
            Float(grade.effects.bloom / 100.0),
            Float(grade.effects.grain / 100.0),
            Float(grade.effects.vignette / 100.0)
        )

        let intensity = Float(min(max(grade.lutIntensity, 0.0), 1.0))
        let domainMin = resolvedCustomLUT?.domainMin ?? SIMD3<Float>(repeating: 0)
        let domainMax = resolvedCustomLUT?.domainMax ?? SIMD3<Float>(repeating: 1)

        func makeBandVec(_ band: HSLColorBand) -> SIMD4<Float> {
            let adj = grade.colorMixer[band]
            return SIMD4<Float>(
                Float(adj.hue / 100.0),
                Float(adj.saturation / 100.0),
                Float(adj.luminance / 100.0),
                0
            )
        }
        let hslBands: Float4x8Tuple = (
            makeBandVec(.red),
            makeBandVec(.orange),
            makeBandVec(.yellow),
            makeBandVec(.green),
            makeBandVec(.aqua),
            makeBandVec(.blue),
            makeBandVec(.purple),
            makeBandVec(.magenta)
        )

        func sampleVec(at idx: Int) -> SIMD4<Float> {
            guard idx < activeSwatches.count else { return .zero }
            let sw = activeSwatches[idx]
            return SIMD4<Float>(
                Float(sw.sampledColorHSL.h),
                Float(sw.sampledColorHSL.s),
                Float(sw.sampledColorHSL.l),
                Float(sw.range / 100.0)
            )
        }
        func shiftVec(at idx: Int) -> SIMD4<Float> {
            guard idx < activeSwatches.count else { return .zero }
            let sw = activeSwatches[idx]
            return SIMD4<Float>(
                Float(sw.hueShift / 100.0),
                Float(sw.saturationShift / 100.0),
                Float(sw.luminanceShift / 100.0),
                0
            )
        }
        let pointColorSamples: Float4x8Tuple = (
            sampleVec(at: 0), sampleVec(at: 1), sampleVec(at: 2), sampleVec(at: 3),
            sampleVec(at: 4), sampleVec(at: 5), sampleVec(at: 6), sampleVec(at: 7)
        )
        let pointColorShifts: Float4x8Tuple = (
            shiftVec(at: 0), shiftVec(at: 1), shiftVec(at: 2), shiftVec(at: 3),
            shiftVec(at: 4), shiftVec(at: 5), shiftVec(at: 6), shiftVec(at: 7)
        )

        let denoiseParams = SIMD4<Float>(
            Float(min(max(grade.denoise.strength / 100.0, 0.0), 1.0)),
            Float(min(max(grade.denoise.temporalStrength / 100.0, 0.0), 1.0)),
            Float(min(max(grade.denoise.chromaStrength / 100.0, 0.0), 1.0)),
            Float(min(max(grade.denoise.detailPreservation / 100.0, 0.0), 1.0))
        )

        var maskTransform0 = SIMD4<Float>(0.5, 0.5, 1.0, 1.0)
        var maskTransform1 = SIMD4<Float>(0.5, 0.5, 0.16, 1.0)
        var maskBoxBounds = SIMD4<Float>(0.25, 0.25, 0.75, 0.75)
        var maskBasic0 = SIMD4<Float>.zero
        var maskBasic1 = SIMD4<Float>.zero
        var resolvedMaskTexture: MTLTexture = dummyMaskTexture

        if shouldApplyVideoMask, let activeMask {
            let curBounds = activeMask.interpolatedBounds(at: presentationTimeSeconds)
            let anchorBounds = activeMask.anchorBounds
            let invScaleX = Float(anchorBounds.width / max(curBounds.width, 0.02))
            let invScaleY = Float(anchorBounds.height / max(curBounds.height, 0.02))
            let uploadedTex = maskTextureLock.withLockUnchecked { $0.textures[activeMask.id] }
            if let uploadedTex {
                resolvedMaskTexture = uploadedTex
            }
            let modeBits: UInt32 = (uploadedTex != nil ? 1 : 0) | (activeMask.isInverted ? 2 : 0)
            maskTransform0 = SIMD4<Float>(
                Float(curBounds.centerX),
                Float(curBounds.centerY),
                min(max(invScaleX, 0.2), 5.0),
                min(max(invScaleY, 0.2), 5.0)
            )
            maskTransform1 = SIMD4<Float>(
                Float(anchorBounds.centerX),
                Float(anchorBounds.centerY),
                Float(activeMask.adjustments.feather),
                Float(activeMask.adjustments.opacity)
            )
            maskBoxBounds = SIMD4<Float>(
                Float(curBounds.minX),
                Float(curBounds.minY),
                Float(curBounds.maxX),
                Float(curBounds.maxY)
            )
            maskBasic0 = SIMD4<Float>(
                Float(activeMask.adjustments.exposure),
                Float(activeMask.adjustments.contrast / 100.0),
                Float(activeMask.adjustments.highlights / 100.0),
                Float(activeMask.adjustments.shadows / 100.0)
            )
            maskBasic1 = SIMD4<Float>(
                Float(activeMask.adjustments.temperature / 100.0),
                Float(activeMask.adjustments.tint / 100.0),
                Float(activeMask.adjustments.saturation / 100.0),
                Float(modeBits)
            )
        }

        let uniforms = MobileGradingUniforms(
            ycbcrToRGB: ycbcrToRGB,
            gamutMatrix: gamutMatrix,
            ycbcrParams0: ycbcrParams0,
            ycbcrParams1: ycbcrParams1,
            primaryBasic0: primaryBasic0,
            primaryBasic1: primaryBasic1,
            primaryBasic2: primaryBasic2,
            primaryBasic3: primaryBasic3,
            lutDomainMin: SIMD4<Float>(domainMin.x, domainMin.y, domainMin.z, intensity),
            lutDomainMax: SIMD4<Float>(domainMax.x, domainMax.y, domainMax.z, 0),
            denoiseParams: denoiseParams,
            flags: flags.rawValue,
            rotationQuarterTurns: UInt32(orientation.quarterTurns),
            isMirrored: orientation.isMirrored ? 1 : 0,
            bypassGrading: bypassGrading ? 1 : 0,
            builtInLookIndex: activeBuiltInLook?.shaderIndex ?? 0,
            lutSize: resolvedCustomLUT?.size ?? 0,
            lutIntensity: intensity,
            toneCurveRefineSat: Float(min(max(grade.toneCurve.refineSaturation / 100.0, 0.0), 1.0)),
            pointColorCount: UInt32(activeSwatches.count),
            selectedPointColorIndex: selectedPointColorIndex,
            reserved0: frameSeed,
            reserved1: 0,
            hslBands: hslBands,
            pointColorSamples: pointColorSamples,
            pointColorShifts: pointColorShifts,
            maskTransform0: maskTransform0,
            maskTransform1: maskTransform1,
            maskBoxBounds: maskBoxBounds,
            maskBasic0: maskBasic0,
            maskBasic1: maskBasic1
        )
        let curveTexture = hasToneCurve ? toneCurveCache.texture(for: grade.toneCurve) : toneCurveCache.dummyTexture
        return (uniforms, resolvedCustomLUT?.texture ?? lutCache.dummyTexture, curveTexture, resolvedMaskTexture)
    }

    private func encodeGradingPass(
        commandBuffer: MTLCommandBuffer,
        lumaTexture: MTLTexture,
        chromaTexture: MTLTexture,
        lutTexture: MTLTexture,
        toneCurveTexture: MTLTexture,
        prevGradedTexture: MTLTexture,
        maskTexture: MTLTexture,
        outputTexture: MTLTexture,
        uniforms: inout MobileGradingUniforms
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "VeyoMobile.Grade"
        encoder.setComputePipelineState(shaderLibrary.gradingPipeline)
        encoder.setTexture(lumaTexture, index: 0)
        encoder.setTexture(chromaTexture, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setTexture(lutTexture, index: 3)
        encoder.setTexture(toneCurveTexture, index: 4)
        encoder.setTexture(prevGradedTexture, index: 5)
        encoder.setTexture(maskTexture, index: 6)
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

    private static func makeDummyPrevFrameTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Failed to allocate dummy temporal denoise texture.")
        }
        var zeroPixel: [UInt16] = [0, 0, 0, 0x3C00]
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &zeroPixel,
            bytesPerRow: MemoryLayout<UInt16>.stride * 4
        )
        return texture
    }

    private static func makeDummyMaskTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Failed to allocate dummy video mask texture.")
        }
        var zero: [UInt8] = [0]
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &zero,
            bytesPerRow: 1
        )
        return texture
    }
}
