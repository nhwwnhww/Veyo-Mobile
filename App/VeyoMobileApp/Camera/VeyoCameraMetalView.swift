@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import os
import QuartzCore
import SwiftUI
import UIKit
import Vision
import VeyoMobileCore
import VeyoPhotoEngine

/// Zero-latency, off-main-thread Metal/CoreImage renderer writing graded camera frames directly to `CAMetalLayer`.
/// Uses a lazily initialized dedicated camera `MTLCommandQueue` and `CIContext` with `cacheIntermediates = false`
/// so default Original mode incurs 0ms shader compilation, 0% GPU cost, and zero main-thread stalls.
public final class CameraMetalPreviewState: @unchecked Sendable {
    private let lock = NSLock()
    private let photoEngine: PhotoEngine
    private let logger = Logger(subsystem: "com.weiweng.veyomobile", category: "CameraPerf")
    private let displayP3ColorSpace: CGColorSpace
    private let extendedLinearP3ColorSpace: CGColorSpace
    private let configRenderQueue = DispatchQueue(label: "com.veyo.mobile.camera.configRender", qos: .userInteractive)

    private var commandQueue: MTLCommandQueue?
    private var cameraCIContext: CIContext?

    private weak var metalLayer: CAMetalLayer?
    private var drawableSize: CGSize = .zero
    private var colorPixelFormat: MTLPixelFormat = .rgba16Float
    private var latestPixelBuffer: CVPixelBuffer?
    private var activeGrade: PhotoGradeSettings = .default
    private var activeBeauty: CameraBeautySettings = .init()
    private var isHDREnabled: Bool = true
    private var isBypassingGrade: Bool = false
    private var isFrontCamera: Bool = false
    private var isPresetRenderingEnabled: Bool = false
    private var isRendering: Bool = false
    private var isActive: Bool = false
    private var didEmitFirstPresetFrame: Bool = false
    private var activePerfTag: String = "none"
    private var windowStartTime: CFTimeInterval = 0
    private var presetFrameCount: Int = 0
    private var presetRenderSumMs: Double = 0
    private var gpuFrameCount: Int = 0
    private var gpuRenderSumMs: Double = 0
    private let faceTracker = CameraFaceLandmarkTracker()

    public var onFirstPresetFrameRendered: (@Sendable () -> Void)?
    public var onFaceDetectedChange: (@Sendable (Bool) -> Void)? {
        didSet { faceTracker.onFaceDetectedChange = onFaceDetectedChange }
    }

    public var hasRenderedCurrentPresetFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPresetRenderingEnabled && didEmitFirstPresetFrame
    }

    public init(photoEngine: PhotoEngine) {
        self.photoEngine = photoEngine
        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let extendedP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.displayP3ColorSpace = displayP3
        self.extendedLinearP3ColorSpace = extendedP3
    }

    /// Lazily allocates the dedicated camera command queue & CIContext strictly on background render threads.
    private func ensureRenderPipeline() -> (MTLCommandQueue, CIContext)? {
        lock.lock()
        if let existingQueue = commandQueue, let existingContext = cameraCIContext {
            lock.unlock()
            return (existingQueue, existingContext)
        }
        lock.unlock()

        let tStart = CACurrentMediaTime()
        guard let queue = photoEngine.metalDevice.makeCommandQueue() else { return nil }
        let ciOptions: [CIContextOption: Any] = [
            .workingColorSpace: extendedLinearP3ColorSpace,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .priorityRequestLow: false
        ]
        let ctx = CIContext(mtlCommandQueue: queue, options: ciOptions)
        let elapsedMs = (CACurrentMediaTime() - tStart) * 1000.0

        lock.lock()
        if let existingQueue = commandQueue, let existingContext = cameraCIContext {
            lock.unlock()
            return (existingQueue, existingContext)
        }
        commandQueue = queue
        cameraCIContext = ctx
        lock.unlock()

        logger.notice("[CameraPerf] Lazy CIContext initialized in \(String(format: "%.1f", elapsedMs))ms")
        return (queue, ctx)
    }

    private static func makePerfTag(isFront: Bool, grade: PhotoGradeSettings, beauty: CameraBeautySettings) -> String {
        let lens = isFront ? "front" : "back"
        var parts: [String] = []
        if beauty.isBeautyEnabled && beauty.beautyIntensity > 0.01 { parts.append("beauty") }
        if beauty.isFaceSlimEnabled && beauty.faceSlimIntensity > 0.01 { parts.append("slim") }
        if grade.isEdited { parts.append("preset") }
        return "\(lens)|\(parts.isEmpty ? "none" : parts.joined(separator: "+"))"
    }

    public func resetFaceTracking() {
        faceTracker.reset()
    }

    public func setActive(_ active: Bool, presetRenderingEnabled: Bool = false) {
        lock.lock()
        isActive = active
        isPresetRenderingEnabled = active ? presetRenderingEnabled : false
        if !active {
            latestPixelBuffer = nil
            didEmitFirstPresetFrame = false
            presetFrameCount = 0
            presetRenderSumMs = 0
            gpuFrameCount = 0
            gpuRenderSumMs = 0
            windowStartTime = 0
        } else if !presetRenderingEnabled {
            didEmitFirstPresetFrame = false
            presetFrameCount = 0
            presetRenderSumMs = 0
            gpuFrameCount = 0
            gpuRenderSumMs = 0
            windowStartTime = 0
        }
        lock.unlock()
        if !active || !presetRenderingEnabled {
            faceTracker.reset()
        }
    }

    @MainActor
    public func attach(layer: CAMetalLayer, drawableSize: CGSize, pixelFormat: MTLPixelFormat) {
        lock.lock()
        self.metalLayer = layer
        self.drawableSize = drawableSize
        self.colorPixelFormat = pixelFormat
        let shouldRenderNow = isActive && isPresetRenderingEnabled && !isRendering && latestPixelBuffer != nil
        if shouldRenderNow {
            isRendering = true
        }
        lock.unlock()

        guard shouldRenderNow else { return }
        configRenderQueue.async { [weak self] in
            self?.renderLatestBufferedFrameOnConfigQueue()
        }
    }

    /// Called directly from `AVCaptureVideoDataOutput`'s high-priority background queue.
    /// In Original mode (Plan A), only updates `latestPixelBuffer` with 0 GPU / 0 CoreImage overhead.
    public func updatePixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        guard isActive else {
            lock.unlock()
            return
        }
        latestPixelBuffer = pixelBuffer
        guard isPresetRenderingEnabled else {
            lock.unlock()
            return
        }
        if isRendering {
            lock.unlock()
            return
        }
        isRendering = true
        let layer = metalLayer
        let size = drawableSize
        let pixelFormat = colorPixelFormat
        let grade = activeGrade
        let beauty = activeBeauty
        let hdr = isHDREnabled
        let bypassed = isBypassingGrade
        lock.unlock()

        if !bypassed && beauty.isActive {
            faceTracker.enqueueIfNeeded(pixelBuffer)
        }

        defer {
            lock.lock()
            isRendering = false
            lock.unlock()
        }

        render(
            pixelBuffer: pixelBuffer,
            into: layer,
            drawableSize: size,
            pixelFormat: pixelFormat,
            grade: grade,
            beauty: beauty,
            isHDR: hdr,
            isBypassed: bypassed
        )
    }

    /// Updates live preset/beauty/HDR settings and triggers an immediate off-main-thread re-render when active.
    public func updateRenderConfig(
        grade: PhotoGradeSettings,
        beauty: CameraBeautySettings = .init(),
        isHDREnabled: Bool,
        isBypassingGrade: Bool,
        isFrontCamera: Bool = false
    ) {
        let shouldRenderGPU = !isBypassingGrade && (grade.isEdited || beauty.isActive)
        let perfTag = Self.makePerfTag(isFront: isFrontCamera, grade: grade, beauty: beauty)
        lock.lock()
        let wasEnabled = isPresetRenderingEnabled
        let tagChanged = (perfTag != activePerfTag)
        self.activeGrade = grade
        self.activeBeauty = beauty
        self.isHDREnabled = isHDREnabled
        self.isBypassingGrade = isBypassingGrade
        self.isFrontCamera = isFrontCamera
        self.isPresetRenderingEnabled = shouldRenderGPU
        if !shouldRenderGPU || (shouldRenderGPU && !wasEnabled) || tagChanged {
            if !shouldRenderGPU || (shouldRenderGPU && !wasEnabled) {
                didEmitFirstPresetFrame = false
            }
            activePerfTag = perfTag
            presetFrameCount = 0
            presetRenderSumMs = 0
            gpuFrameCount = 0
            gpuRenderSumMs = 0
            windowStartTime = 0
        }
        let shouldRenderNow = isActive && shouldRenderGPU && !isRendering && latestPixelBuffer != nil
        if shouldRenderNow {
            isRendering = true
        }
        let bufferedForVision = (isActive && !isBypassingGrade && beauty.isActive) ? latestPixelBuffer : nil
        lock.unlock()

        if !beauty.isActive || isBypassingGrade {
            faceTracker.reset()
        } else if let bufferedForVision {
            faceTracker.enqueueIfNeeded(bufferedForVision)
        }

        guard shouldRenderNow else { return }
        configRenderQueue.async { [weak self] in
            self?.renderLatestBufferedFrameOnConfigQueue()
        }
    }

    private func renderLatestBufferedFrameOnConfigQueue() {
        defer {
            lock.lock()
            isRendering = false
            lock.unlock()
        }
        lock.lock()
        let active = isActive
        let presetEnabled = isPresetRenderingEnabled
        let buffer = latestPixelBuffer
        let layer = metalLayer
        let size = drawableSize
        let pixelFormat = colorPixelFormat
        let grade = activeGrade
        let beauty = activeBeauty
        let hdr = isHDREnabled
        let bypassed = isBypassingGrade
        lock.unlock()

        guard active, presetEnabled, let buffer else { return }
        render(
            pixelBuffer: buffer,
            into: layer,
            drawableSize: size,
            pixelFormat: pixelFormat,
            grade: grade,
            beauty: beauty,
            isHDR: hdr,
            isBypassed: bypassed
        )
    }

    /// Captures a small downscaled CIImage from the latest live camera frame for preset thumbnails.
    public func captureThumbnailBaseCI() -> CIImage? {
        lock.lock()
        let buffer = latestPixelBuffer
        lock.unlock()
        guard let buffer else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        let extent = ci.extent
        let maxSide = max(extent.width, extent.height)
        guard maxSide > 0 else { return nil }
        let scale = min(1.0, 140.0 / maxSide)
        return ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    private func render(
        pixelBuffer: CVPixelBuffer,
        into layer: CAMetalLayer?,
        drawableSize: CGSize,
        pixelFormat: MTLPixelFormat,
        grade: PhotoGradeSettings,
        beauty: CameraBeautySettings,
        isHDR: Bool,
        isBypassed: Bool
    ) {
        guard let layer,
              drawableSize.width > 1,
              drawableSize.height > 1,
              let (queue, ciCtx) = ensureRenderPipeline() else {
            return
        }

        var shouldNotifyFirstPreset = false
        autoreleasepool {
            let tStart = CACurrentMediaTime()
            guard let drawable = layer.nextDrawable(),
                  let commandBuffer = queue.makeCommandBuffer() else {
                return
            }

            var image = CIImage(cvPixelBuffer: pixelBuffer)
            if !isBypassed && beauty.isActive {
                let face = faceTracker.currentGeometry()
                image = CameraBeautyProcessor.apply(to: image, settings: beauty, face: face, isPreview: true)
            }
            if !isBypassed && grade.isEdited {
                image = photoEngine.applyGrade(
                    grade,
                    to: image,
                    applyColorAdjustments: true,
                    applyCrop: false,
                    isPreview: true,
                    refineSmartBrushEdges: false
                )
            }

            let srcExtent = image.extent
            guard srcExtent.width > 0, srcExtent.height > 0 else { return }

            // Aspect-fill into the full-bleed CAMetalLayer drawable bounds
            let scaleX = drawableSize.width / srcExtent.width
            let scaleY = drawableSize.height / srcExtent.height
            let scale = max(scaleX, scaleY)

            let scaledWidth = srcExtent.width * scale
            let scaledHeight = srcExtent.height * scale
            let offsetX = (drawableSize.width - scaledWidth) * 0.5 - srcExtent.origin.x * scale
            let offsetY = (drawableSize.height - scaledHeight) * 0.5 - srcExtent.origin.y * scale

            let transform = CGAffineTransform(translationX: offsetX, y: offsetY)
                .scaledBy(x: scale, y: scale)
            let positioned = image.transformed(by: transform)
            let bounds = CGRect(origin: .zero, size: drawableSize)

            let outputColorSpace = isHDR ? extendedLinearP3ColorSpace : displayP3ColorSpace
            let destination = CIRenderDestination(
                width: Int(drawableSize.width),
                height: Int(drawableSize.height),
                pixelFormat: pixelFormat,
                commandBuffer: commandBuffer,
                mtlTextureProvider: { () -> MTLTexture in
                    drawable.texture
                }
            )
            destination.colorSpace = outputColorSpace

            commandBuffer.addCompletedHandler { [weak self] cb in
                let gpuEnd = cb.gpuEndTime
                let gpuStart = cb.gpuStartTime
                guard let self, gpuEnd > gpuStart else { return }
                let gpuMs = (gpuEnd - gpuStart) * 1000.0
                self.lock.lock()
                self.gpuRenderSumMs += gpuMs
                self.gpuFrameCount += 1
                self.lock.unlock()
            }

            _ = try? ciCtx.startTask(toRender: positioned, from: bounds, to: destination, at: .zero)
            commandBuffer.present(drawable)
            commandBuffer.commit()

            let now = CACurrentMediaTime()
            let submitMs = (now - tStart) * 1000.0
            var perfSummary: (tag: String, avgSubmitMs: Double, avgGpuMs: Double, fps: Double)?
            var firstFrameTag: String?

            lock.lock()
            let currentTag = activePerfTag
            if windowStartTime <= 0 {
                windowStartTime = now
            }
            if !didEmitFirstPresetFrame {
                didEmitFirstPresetFrame = true
                shouldNotifyFirstPreset = true
                firstFrameTag = currentTag
            }
            presetFrameCount += 1
            presetRenderSumMs += submitMs
            if presetFrameCount >= 60 {
                let elapsed = max(0.001, now - windowStartTime)
                let avgSubmit = presetRenderSumMs / Double(presetFrameCount)
                let avgGpu = gpuFrameCount > 0 ? (gpuRenderSumMs / Double(gpuFrameCount)) : 0
                let fps = Double(presetFrameCount) / elapsed
                perfSummary = (currentTag, avgSubmit, avgGpu, fps)
                presetFrameCount = 0
                presetRenderSumMs = 0
                gpuFrameCount = 0
                gpuRenderSumMs = 0
                windowStartTime = now
            }
            lock.unlock()

            if let firstFrameTag {
                logger.notice("[CameraPerf] T5_gpu [\(firstFrameTag)] firstFrame submit=\(String(format: "%.1f", submitMs))ms (src=\(Int(srcExtent.width))x\(Int(srcExtent.height)) -> dst=\(Int(drawableSize.width))x\(Int(drawableSize.height)))")
            }
            if let perfSummary {
                logger.notice("[CameraPerf] Metal [\(perfSummary.tag)] avg submit=\(String(format: "%.2f", perfSummary.avgSubmitMs))ms gpu=\(String(format: "%.2f", perfSummary.avgGpuMs))ms fps=\(String(format: "%.1f", perfSummary.fps)) (60 frames)")
            }
        }

        if shouldNotifyFirstPreset {
            onFirstPresetFrameRendered?()
        }
    }
}

/// Native `CAMetalLayer`-backed UIView for zero-overhead, full-bleed graded preset overlay.
@MainActor
final class CameraMetalLayerView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer {
        // Guaranteed by `layerClass`.
        layer as! CAMetalLayer
    }

    private let previewState: CameraMetalPreviewState
    private var configuredHDR: Bool?

    init(device: MTLDevice, previewState: CameraMetalPreviewState, isHDREnabled: Bool) {
        self.previewState = previewState
        super.init(frame: .zero)
        isOpaque = true
        backgroundColor = .black

        let mLayer = metalLayer
        mLayer.device = device
        mLayer.framebufferOnly = false
        mLayer.presentsWithTransaction = false
        mLayer.allowsNextDrawableTimeout = true
        mLayer.contentsScale = min(UIScreen.main.scale, 2.0)
        applyHDRConfiguration(isHDREnabled)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyHDRConfiguration(_ hdr: Bool) {
        guard configuredHDR != hdr else { return }
        configuredHDR = hdr
        let mLayer = metalLayer
        let targetFormat: MTLPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        mLayer.pixelFormat = targetFormat
        mLayer.wantsExtendedDynamicRangeContent = hdr
        let targetCS = hdr
            ? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            : CGColorSpace(name: CGColorSpace.displayP3)
        if let targetCS {
            mLayer.colorspace = targetCS
        }
        syncDrawableGeometry()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncDrawableGeometry()
    }

    func syncDrawableGeometry() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        // Cap preview backing scale at 2.0x (~307 PPI on Pro Max) to halve RGBA16F GPU bandwidth while staying razor-sharp.
        let screenScale = window?.screen.scale ?? UIScreen.main.scale
        let scale = min(screenScale, 2.0)
        let mLayer = metalLayer
        if mLayer.contentsScale != scale {
            mLayer.contentsScale = scale
        }
        let pixelSize = CGSize(
            width: max(1, (bounds.width * scale).rounded()),
            height: max(1, (bounds.height * scale).rounded())
        )
        if mLayer.drawableSize != pixelSize {
            mLayer.drawableSize = pixelSize
        }
        previewState.attach(layer: mLayer, drawableSize: pixelSize, pixelFormat: mLayer.pixelFormat)
    }
}

/// Dual-path camera viewfinder container:
/// - Base layer: persistent `AVCaptureVideoPreviewLayer` (ISP -> IOSurface -> WindowServer, 0ms compile, 0% GPU).
/// - Overlay layer: lazy `CameraMetalLayerView` revealed only after the first graded preset frame is submitted.
@MainActor
final class CameraDualPathViewfinderView: UIView {
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let metalView: CameraMetalLayerView
    private let previewState: CameraMetalPreviewState
    private var showsPresetOverlay: Bool = false
    private var didNotifyMount: Bool = false
    private var onViewfinderMounted: (() -> Void)?

    init(
        previewLayer: AVCaptureVideoPreviewLayer,
        device: MTLDevice,
        previewState: CameraMetalPreviewState,
        isHDREnabled: Bool,
        showsPresetOverlay: Bool,
        onViewfinderMounted: @escaping () -> Void
    ) {
        self.previewLayer = previewLayer
        self.previewState = previewState
        self.onViewfinderMounted = onViewfinderMounted
        self.metalView = CameraMetalLayerView(
            device: device,
            previewState: previewState,
            isHDREnabled: isHDREnabled
        )
        super.init(frame: .zero)

        isOpaque = true
        backgroundColor = .black
        isUserInteractionEnabled = false
        clipsToBounds = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if previewLayer.superlayer !== layer {
            previewLayer.removeFromSuperlayer()
            layer.insertSublayer(previewLayer, at: 0)
        }
        if previewLayer.videoGravity != .resizeAspectFill {
            previewLayer.videoGravity = .resizeAspectFill
        }
        CATransaction.commit()

        metalView.isUserInteractionEnabled = false
        addSubview(metalView)

        previewState.onFirstPresetFrameRendered = { [weak self] in
            Task { @MainActor [weak self] in
                self?.revealPresetOverlayIfNeeded()
            }
        }

        // Apply initial overlay visibility explicitly.
        self.showsPresetOverlay = !showsPresetOverlay
        setShowsPresetOverlay(showsPresetOverlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }

    func applyHDRConfiguration(_ hdr: Bool) {
        metalView.applyHDRConfiguration(hdr)
    }

    func setShowsPresetOverlay(_ show: Bool) {
        if showsPresetOverlay == show {
            if show && metalView.alpha < 1 && previewState.hasRenderedCurrentPresetFrame {
                metalView.alpha = 1.0
            }
            return
        }
        showsPresetOverlay = show
        if show {
            metalView.isHidden = false
            metalView.syncDrawableGeometry()
            metalView.alpha = previewState.hasRenderedCurrentPresetFrame ? 1.0 : 0.0
        } else {
            metalView.alpha = 0.0
            metalView.isHidden = true
        }
    }

    private func revealPresetOverlayIfNeeded() {
        guard showsPresetOverlay else { return }
        metalView.isHidden = false
        metalView.alpha = 1.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()

        metalView.frame = bounds

        if !didNotifyMount && bounds.width > 1 && bounds.height > 1 {
            didNotifyMount = true
            onViewfinderMounted?()
        }
    }

    func detachPreviewLayerIfOwned() {
        if previewLayer.superlayer === layer {
            previewLayer.removeFromSuperlayer()
        }
    }
}

/// Dual-path zero-copy hardware preview + on-demand Metal preset overlay viewfinder.
struct VeyoCameraViewfinderView: UIViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer
    let photoEngine: PhotoEngine
    let previewState: CameraMetalPreviewState
    let isHDREnabled: Bool
    let showsPresetOverlay: Bool
    let onViewfinderMounted: () -> Void

    func makeUIView(context: Context) -> CameraDualPathViewfinderView {
        CameraDualPathViewfinderView(
            previewLayer: previewLayer,
            device: photoEngine.metalDevice,
            previewState: previewState,
            isHDREnabled: isHDREnabled,
            showsPresetOverlay: showsPresetOverlay,
            onViewfinderMounted: onViewfinderMounted
        )
    }

    func updateUIView(_ uiView: CameraDualPathViewfinderView, context: Context) {
        uiView.applyHDRConfiguration(isHDREnabled)
        uiView.setShowsPresetOverlay(showsPresetOverlay)
    }

    static func dismantleUIView(_ uiView: CameraDualPathViewfinderView, coordinator: ()) {
        uiView.detachPreviewLayerIfOwned()
    }
}

// MARK: - Background Vision Face Landmark Tracker (Throttled, Non-Blocking)

/// Runs `VNDetectFaceLandmarksRequest` on a dedicated serial background queue (~15Hz) with EMA smoothing
/// so real-time face slimming and face-localized skin beauty never stall `MainActor` or camera frames.
public final class CameraFaceLandmarkTracker: @unchecked Sendable {
    private struct PixelBufferBox: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.weiweng.veyomobile", category: "CameraPerf")
    private let visionQueue = DispatchQueue(label: "com.veyo.mobile.camera.visionFace", qos: .userInitiated)
    private var isDetecting: Bool = false
    private var lastSubmittedTime: TimeInterval = 0
    private var smoothedFace: CameraTrackedFaceGeometry?
    private var lastReportedDetected: Bool = false
    private var visionRunCount: Int = 0
    private var visionSumMs: Double = 0
    private var visionMaxMs: Double = 0

    private let minDetectionInterval: TimeInterval = 0.065 // ~15 Hz
    private let faceExpirationSeconds: TimeInterval = 0.65
    private let emaAlpha: CGFloat = 0.36

    public var onFaceDetectedChange: (@Sendable (Bool) -> Void)?

    public init() {}

    public func reset() {
        let shouldNotify: Bool
        let callback: (@Sendable (Bool) -> Void)?
        lock.lock()
        smoothedFace = nil
        lastSubmittedTime = 0
        visionRunCount = 0
        visionSumMs = 0
        visionMaxMs = 0
        shouldNotify = lastReportedDetected
        lastReportedDetected = false
        callback = onFaceDetectedChange
        lock.unlock()
        if shouldNotify {
            callback?(false)
        }
    }

    public func currentGeometry() -> CameraTrackedFaceGeometry? {
        let now = CACurrentMediaTime()
        let callback: (@Sendable (Bool) -> Void)?
        var didExpire = false
        let result: CameraTrackedFaceGeometry?

        lock.lock()
        if let face = smoothedFace {
            if now - face.timestamp <= faceExpirationSeconds {
                result = face
            } else {
                smoothedFace = nil
                result = nil
                if lastReportedDetected {
                    lastReportedDetected = false
                    didExpire = true
                }
            }
        } else {
            result = nil
        }
        callback = onFaceDetectedChange
        lock.unlock()

        if didExpire {
            callback?(false)
        }
        return result
    }

    public func enqueueIfNeeded(_ pixelBuffer: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        lock.lock()
        if isDetecting || (now - lastSubmittedTime) < minDetectionInterval {
            lock.unlock()
            return
        }
        isDetecting = true
        lastSubmittedTime = now
        lock.unlock()

        let box = PixelBufferBox(buffer: pixelBuffer)
        visionQueue.async { [weak self] in
            guard let self else { return }
            let tStart = CACurrentMediaTime()
            let detected = Self.detectPrimaryFace(in: box.buffer, timestamp: tStart)
            let detectMs = (CACurrentMediaTime() - tStart) * 1000.0
            self.commitDetection(detected, detectMs: detectMs)
        }
    }

    private func commitDetection(_ detected: CameraTrackedFaceGeometry?, detectMs: Double) {
        let now = CACurrentMediaTime()
        var notifyValue: Bool?
        var visionLog: (avg: Double, maxMs: Double, hasFace: Bool, yawDeg: Double, pitchDeg: Double, rollDeg: Double, lW: Double, rW: Double)?
        let callback: (@Sendable (Bool) -> Void)?

        lock.lock()
        isDetecting = false
        if let detected {
            if let prev = smoothedFace, (now - prev.timestamp) <= faceExpirationSeconds {
                smoothedFace = Self.blend(previous: prev, next: detected, alpha: emaAlpha)
            } else {
                smoothedFace = detected
            }
            if !lastReportedDetected {
                lastReportedDetected = true
                notifyValue = true
            }
        } else if let prev = smoothedFace, (now - prev.timestamp) > faceExpirationSeconds {
            smoothedFace = nil
            if lastReportedDetected {
                lastReportedDetected = false
                notifyValue = false
            }
        }

        visionRunCount += 1
        visionSumMs += detectMs
        if detectMs > visionMaxMs {
            visionMaxMs = detectMs
        }
        if visionRunCount >= 15 {
            let avg = visionSumMs / Double(visionRunCount)
            let faceSnap = smoothedFace
            let yawDeg = (faceSnap?.yawRadians ?? 0) * 180.0 / .pi
            let pitchDeg = (faceSnap?.pitchRadians ?? 0) * 180.0 / .pi
            let rollDeg = (faceSnap?.rollRadians ?? 0) * 180.0 / .pi
            let lW = Double(faceSnap?.leftSideWeight ?? 0)
            let rW = Double(faceSnap?.rightSideWeight ?? 0)
            visionLog = (avg, visionMaxMs, faceSnap != nil, yawDeg, pitchDeg, rollDeg, lW, rW)
            visionRunCount = 0
            visionSumMs = 0
            visionMaxMs = 0
        }

        callback = onFaceDetectedChange
        lock.unlock()

        if let visionLog {
            logger.notice("[CameraPerf] Vision faceDetect avg=\(String(format: "%.1f", visionLog.avg))ms max=\(String(format: "%.1f", visionLog.maxMs))ms (15 runs, detected=\(visionLog.hasFace), yaw=\(String(format: "%.0f", visionLog.yawDeg))°, pitch=\(String(format: "%.0f", visionLog.pitchDeg))°, roll=\(String(format: "%.0f", visionLog.rollDeg))°, L/R=\(String(format: "%.2f", visionLog.lW))/\(String(format: "%.2f", visionLog.rW)))")
        }

        if let notifyValue {
            callback?(notifyValue)
        }
    }

    /// One-shot synchronous Vision face detection for still-photo capture baking.
    public static func detectPrimaryFace(in ciImage: CIImage) -> CameraTrackedFaceGeometry? {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(ciImage: ciImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else { return nil }
            return extractPrimaryGeometry(from: observations, timestamp: CACurrentMediaTime())
        } catch {
            return nil
        }
    }

    private static func detectPrimaryFace(in pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) -> CameraTrackedFaceGeometry? {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else { return nil }
            return extractPrimaryGeometry(from: observations, timestamp: timestamp)
        } catch {
            return nil
        }
    }

    private static func extractPrimaryGeometry(
        from observations: [VNFaceObservation],
        timestamp: TimeInterval
    ) -> CameraTrackedFaceGeometry? {
        guard let primary = observations.max(by: {
            ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
        }) else {
            return nil
        }

        let box = primary.boundingBox
        guard box.width > 0.03, box.height > 0.03 else { return nil }

        // Default anchors from bounding box in case contour landmarks are partially occluded
        var faceCenter = CGPoint(x: box.midX, y: box.midY)
        var leftCheek = CGPoint(x: box.minX + box.width * 0.14, y: box.minY + box.height * 0.44)
        var rightCheek = CGPoint(x: box.maxX - box.width * 0.14, y: box.minY + box.height * 0.44)
        var leftJaw = CGPoint(x: box.minX + box.width * 0.22, y: box.minY + box.height * 0.24)
        var rightJaw = CGPoint(x: box.maxX - box.width * 0.22, y: box.minY + box.height * 0.24)
        var chin = CGPoint(x: box.midX, y: box.minY + box.height * 0.04)

        if let contour = primary.landmarks?.faceContour, contour.pointCount >= 9 {
            let pts = contour.normalizedPoints.map { pt in
                CGPoint(
                    x: box.origin.x + pt.x * box.size.width,
                    y: box.origin.y + pt.y * box.size.height
                )
            }
            let count = pts.count
            let lastIdx = count - 1
            // Vision faceContour runs temple -> jaw -> chin (mid) -> jaw -> temple; mirror indices symmetrically.
            let leftCheekIdx = max(0, min(lastIdx, Int((Double(lastIdx) * 0.22).rounded())))
            let rightCheekIdx = lastIdx - leftCheekIdx
            let leftJawIdx = max(0, min(lastIdx, Int((Double(lastIdx) * 0.36).rounded())))
            let rightJawIdx = lastIdx - leftJawIdx
            let chinIdx = count / 2

            leftCheek = pts[leftCheekIdx]
            leftJaw = pts[leftJawIdx]
            chin = pts[chinIdx]
            rightJaw = pts[rightJawIdx]
            rightCheek = pts[rightCheekIdx]

            if let nose = primary.landmarks?.noseCrest, nose.pointCount > 0 {
                let noseMid = nose.normalizedPoints[nose.pointCount / 2]
                faceCenter = CGPoint(
                    x: box.origin.x + noseMid.x * box.size.width,
                    y: box.origin.y + noseMid.y * box.size.height
                )
            }
        }

        let yaw = primary.yaw?.doubleValue ?? 0.0
        let pitch = primary.pitch?.doubleValue ?? 0.0
        let roll = primary.roll?.doubleValue ?? 0.0

        // Pose-adaptive attenuation: keep full strength on frontal faces, smoothly fade off on profile / extreme pitch.
        let absYaw = abs(yaw)
        let yawFactor: Double
        if absYaw <= 0.35 {
            yawFactor = 1.0
        } else if absYaw <= 0.96 {
            let k = (absYaw - 0.35) / (0.96 - 0.35)
            yawFactor = 1.0 - k * 0.65
        } else if absYaw <= 1.22 {
            let k = (absYaw - 0.96) / (1.22 - 0.96)
            yawFactor = 0.35 - k * 0.20
        } else {
            yawFactor = 0.15
        }

        let absPitch = abs(pitch)
        let pitchFactor: Double
        if absPitch <= 0.45 {
            pitchFactor = 1.0
        } else if absPitch <= 0.95 {
            let k = (absPitch - 0.45) / (0.95 - 0.45)
            pitchFactor = 1.0 - k * 0.40
        } else {
            pitchFactor = 0.60
        }

        // Geometric foreshortening guard along the tilted midline normal so occluded side never pulls background.
        let mdx = chin.x - faceCenter.x
        let mdy = chin.y - faceCenter.y
        let mLen = max(0.0001, hypot(mdx, mdy))
        let normalX = -mdy / mLen
        let normalY = mdx / mLen
        let dLeft = abs((leftCheek.x - faceCenter.x) * normalX + (leftCheek.y - faceCenter.y) * normalY)
        let dRight = abs((rightCheek.x - faceCenter.x) * normalX + (rightCheek.y - faceCenter.y) * normalY)
        let avgHalf = max(0.001, (dLeft + dRight) * 0.5)
        let leftGeo = min(max((dLeft / avgHalf - 0.25) / 0.47, 0.15), 1.0)
        let rightGeo = min(max((dRight / avgHalf - 0.25) / 0.47, 0.15), 1.0)
        let globalPoseWeight = CGFloat(yawFactor * pitchFactor)

        return CameraTrackedFaceGeometry(
            faceRect: box,
            faceCenter: faceCenter,
            leftCheekAnchor: leftCheek,
            rightCheekAnchor: rightCheek,
            leftJawAnchor: leftJaw,
            rightJawAnchor: rightJaw,
            chinPoint: chin,
            yawRadians: yaw,
            pitchRadians: pitch,
            rollRadians: roll,
            leftSideWeight: globalPoseWeight * leftGeo,
            rightSideWeight: globalPoseWeight * rightGeo,
            timestamp: timestamp
        )
    }

    private static func blend(
        previous: CameraTrackedFaceGeometry,
        next: CameraTrackedFaceGeometry,
        alpha: CGFloat
    ) -> CameraTrackedFaceGeometry {
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * alpha }
        func lerpD(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(alpha) }
        func lerpPt(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: lerp(a.x, b.x), y: lerp(a.y, b.y))
        }
        let rect = CGRect(
            x: lerp(previous.faceRect.origin.x, next.faceRect.origin.x),
            y: lerp(previous.faceRect.origin.y, next.faceRect.origin.y),
            width: lerp(previous.faceRect.size.width, next.faceRect.size.width),
            height: lerp(previous.faceRect.size.height, next.faceRect.size.height)
        )
        return CameraTrackedFaceGeometry(
            faceRect: rect,
            faceCenter: lerpPt(previous.faceCenter, next.faceCenter),
            leftCheekAnchor: lerpPt(previous.leftCheekAnchor, next.leftCheekAnchor),
            rightCheekAnchor: lerpPt(previous.rightCheekAnchor, next.rightCheekAnchor),
            leftJawAnchor: lerpPt(previous.leftJawAnchor, next.leftJawAnchor),
            rightJawAnchor: lerpPt(previous.rightJawAnchor, next.rightJawAnchor),
            chinPoint: lerpPt(previous.chinPoint, next.chinPoint),
            yawRadians: lerpD(previous.yawRadians, next.yawRadians),
            pitchRadians: lerpD(previous.pitchRadians, next.pitchRadians),
            rollRadians: lerpD(previous.rollRadians, next.rollRadians),
            leftSideWeight: lerp(previous.leftSideWeight, next.leftSideWeight),
            rightSideWeight: lerp(previous.rightSideWeight, next.rightSideWeight),
            timestamp: next.timestamp
        )
    }
}

// MARK: - Single-Pass Metal CIWarpKernel Cache

private final class FaceSlimWarpKernelCache: @unchecked Sendable {
    static let shared = FaceSlimWarpKernelCache()

    private let lock = NSLock()
    private var didAttemptCompile = false
    private var cachedKernel: CIWarpKernel?

    private static let metalSource = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static inline float2 veyoDirectionalAnchorOffset(
        float2 p,
        float2 anchor,
        float2 target,
        float rIn,
        float rOut,
        float rTan,
        float strengthPx
    ) {
        if (strengthPx <= 0.001f) {
            return float2(0.0f);
        }
        float2 toTarget = target - anchor;
        float distToTarget = length(toTarget);
        if (distToTarget <= 1.0f) {
            return float2(0.0f);
        }
        float2 u = toTarget / distToTarget;
        float2 t = float2(-u.y, u.x);

        float2 rel = p - anchor;
        float alongIn = dot(rel, u);
        float alongTan = dot(rel, t);

        // Asymmetric compact support: softer taper inward toward features, tighter falloff outward so background lines stay straight.
        float rAxis = (alongIn >= 0.0f) ? rIn : rOut;
        float nx = alongIn / max(rAxis, 1.0f);
        float ny = alongTan / max(rTan, 1.0f);
        float q2 = nx * nx + ny * ny;
        if (q2 >= 1.0f) {
            return float2(0.0f);
        }
        float oneMinusQ2 = 1.0f - q2;
        float w = oneMinusQ2 * oneMinusQ2 * oneMinusQ2 * exp(-0.8f * q2);
        return -u * (strengthPx * w);
    }

    extern "C" {
        [[stitchable]] float2 veyoFaceSlimWarp(
            float4 leftCheek,
            float4 rightCheek,
            float4 leftJaw,
            float4 rightJaw,
            float4 cheekRadiiAndStrength,
            float4 jawRadiiAndStrength,
            coreimage::destination dest
        ) {
            float2 p = dest.coord();
            float2 offset = float2(0.0f);

            float cheekRIn = cheekRadiiAndStrength.x;
            float cheekROut = cheekRadiiAndStrength.y;
            float cheekRTan = cheekRIn * 0.85f;
            offset += veyoDirectionalAnchorOffset(p, leftCheek.xy, leftCheek.zw, cheekRIn, cheekROut, cheekRTan, cheekRadiiAndStrength.z);
            offset += veyoDirectionalAnchorOffset(p, rightCheek.xy, rightCheek.zw, cheekRIn, cheekROut, cheekRTan, cheekRadiiAndStrength.w);

            float jawRIn = jawRadiiAndStrength.x;
            float jawROut = jawRadiiAndStrength.y;
            float jawRTan = jawRIn * 0.85f;
            offset += veyoDirectionalAnchorOffset(p, leftJaw.xy, leftJaw.zw, jawRIn, jawROut, jawRTan, jawRadiiAndStrength.z);
            offset += veyoDirectionalAnchorOffset(p, rightJaw.xy, rightJaw.zw, jawRIn, jawROut, jawRTan, jawRadiiAndStrength.w);

            return p + offset;
        }
    }
    """

    func kernel() -> CIWarpKernel? {
        lock.lock()
        defer { lock.unlock() }
        if !didAttemptCompile {
            didAttemptCompile = true
            cachedKernel = try? CIKernel.kernels(withMetalString: Self.metalSource)
                .compactMap { $0 as? CIWarpKernel }
                .first
        }
        return cachedKernel
    }
}

// MARK: - GPU CoreImage One-Tap Beauty & Face-Slimming Processor

/// Stateless, GPU-backed CoreImage + Metal processor for natural one-tap portrait beauty and face-contour slimming.
/// Uses a single-pass stitchable Metal `CIWarpKernel` for background-safe slimming and a 0.5x downsampled smoothing branch in preview.
public enum CameraBeautyProcessor {
    public static func apply(
        to input: CIImage,
        settings: CameraBeautySettings,
        face: CameraTrackedFaceGeometry?,
        isPreview: Bool = true
    ) -> CIImage {
        guard settings.isActive else { return input }
        let extent = input.extent
        guard extent.width > 1, extent.height > 1 else { return input }

        var output = input

        // 1. One-Tap Face Slimming (single-pass directional Metal CIWarpKernel with pose-adaptive attenuation)
        if settings.isFaceSlimEnabled, settings.faceSlimIntensity > 0.01, let face {
            output = applyFaceSlimming(to: output, extent: extent, face: face, intensity: settings.faceSlimIntensity)
        }

        // 2. One-Tap Portrait Beauty (0.5x downsampled skin smoothing in preview + luminous complexion lift)
        if settings.isBeautyEnabled, settings.beautyIntensity > 0.01 {
            output = applyPortraitBeauty(to: output, extent: extent, face: face, intensity: settings.beautyIntensity, isPreview: isPreview)
        }

        return output.cropped(to: extent)
    }

    private static func applyFaceSlimming(
        to image: CIImage,
        extent: CGRect,
        face: CameraTrackedFaceGeometry,
        intensity: Double
    ) -> CIImage {
        let clampedIntensity = min(max(intensity, 0.0), 1.0)
        let faceWidthPx = face.faceRect.width * extent.width
        let faceHeightPx = face.faceRect.height * extent.height
        let baseSize = max(faceWidthPx, faceHeightPx)
        guard baseSize > 24 else { return image }

        func toPixel(_ norm: CGPoint) -> CGPoint {
            CGPoint(
                x: extent.origin.x + norm.x * extent.width,
                y: extent.origin.y + norm.y * extent.height
            )
        }
        func lerpPt(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        let centerPx = toPixel(face.faceCenter)
        let leftCheekPx = toPixel(face.leftCheekAnchor)
        let rightCheekPx = toPixel(face.rightCheekAnchor)
        let leftJawPx = toPixel(face.leftJawAnchor)
        let rightJawPx = toPixel(face.rightJawAnchor)
        let chinPx = toPixel(face.chinPoint)

        // Targets along the tilted midline (center -> chin)
        let cheekTarget = lerpPt(centerPx, chinPx, 0.28)
        let jawTarget = lerpPt(centerPx, chinPx, 0.62)

        let leftCheekDist = hypot(leftCheekPx.x - cheekTarget.x, leftCheekPx.y - cheekTarget.y)
        let rightCheekDist = hypot(rightCheekPx.x - cheekTarget.x, rightCheekPx.y - cheekTarget.y)
        let halfFaceWidth = max(14.0, (leftCheekDist + rightCheekDist) * 0.5)

        let baseCheekDisp = halfFaceWidth * 0.105 * CGFloat(clampedIntensity)
        let baseJawDisp = halfFaceWidth * 0.115 * CGFloat(clampedIntensity)
        let leftCheekStr = baseCheekDisp * face.leftSideWeight
        let rightCheekStr = baseCheekDisp * face.rightSideWeight
        let leftJawStr = baseJawDisp * face.leftSideWeight
        let rightJawStr = baseJawDisp * face.rightSideWeight

        let maxStr = max(max(leftCheekStr, rightCheekStr), max(leftJawStr, rightJawStr))
        guard maxStr > 0.05 else { return image }

        let cheekRIn = max(24.0, halfFaceWidth * 0.80)
        let cheekROut = max(halfFaceWidth * 0.50, max(leftCheekStr, rightCheekStr) * 3.6)
        let jawRIn = max(20.0, halfFaceWidth * 0.72)
        let jawROut = max(halfFaceWidth * 0.46, max(leftJawStr, rightJawStr) * 3.6)

        if let warpKernel = FaceSlimWarpKernelCache.shared.kernel() {
            let clamped = image.clampedToExtent()
            let roiPad = maxStr + 4.0
            let args: [Any] = [
                CIVector(x: leftCheekPx.x, y: leftCheekPx.y, z: cheekTarget.x, w: cheekTarget.y),
                CIVector(x: rightCheekPx.x, y: rightCheekPx.y, z: cheekTarget.x, w: cheekTarget.y),
                CIVector(x: leftJawPx.x, y: leftJawPx.y, z: jawTarget.x, w: jawTarget.y),
                CIVector(x: rightJawPx.x, y: rightJawPx.y, z: jawTarget.x, w: jawTarget.y),
                CIVector(x: cheekRIn, y: cheekROut, z: leftCheekStr, w: rightCheekStr),
                CIVector(x: jawRIn, y: jawROut, z: leftJawStr, w: rightJawStr)
            ]
            if let warped = warpKernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect.insetBy(dx: -roiPad, dy: -roiPad) },
                image: clamped,
                arguments: args
            ) {
                return warped.cropped(to: extent)
            }
        }

        // Fallback if dynamic Metal stitchable libraries are unavailable.
        func inwardAnchor(from edge: CGPoint, toward target: CGPoint, ratio: CGFloat) -> CGPoint {
            CGPoint(x: edge.x + (target.x - edge.x) * ratio, y: edge.y + (target.y - edge.y) * ratio)
        }
        var working = image.clampedToExtent()
        let cheekRadius = Float(max(24, faceWidthPx * 0.42))
        working = applyBumpPinch(to: working, center: inwardAnchor(from: leftCheekPx, toward: cheekTarget, ratio: 0.24), radius: cheekRadius, scale: Float(-0.20 * clampedIntensity * Double(face.leftSideWeight)))
        working = applyBumpPinch(to: working, center: inwardAnchor(from: rightCheekPx, toward: cheekTarget, ratio: 0.24), radius: cheekRadius, scale: Float(-0.20 * clampedIntensity * Double(face.rightSideWeight)))
        let jawRadius = Float(max(20, faceWidthPx * 0.36))
        working = applyBumpPinch(to: working, center: inwardAnchor(from: leftJawPx, toward: jawTarget, ratio: 0.26), radius: jawRadius, scale: Float(-0.17 * clampedIntensity * Double(face.leftSideWeight)))
        working = applyBumpPinch(to: working, center: inwardAnchor(from: rightJawPx, toward: jawTarget, ratio: 0.26), radius: jawRadius, scale: Float(-0.17 * clampedIntensity * Double(face.rightSideWeight)))
        return working.cropped(to: extent)
    }

    private static func applyBumpPinch(
        to image: CIImage,
        center: CGPoint,
        radius: Float,
        scale: Float
    ) -> CIImage {
        let filter = CIFilter.bumpDistortion()
        filter.inputImage = image
        filter.center = center
        filter.radius = radius
        filter.scale = scale
        return filter.outputImage ?? image
    }

    private static func applyPortraitBeauty(
        to image: CIImage,
        extent: CGRect,
        face: CameraTrackedFaceGeometry?,
        intensity: Double,
        isPreview: Bool
    ) -> CIImage {
        let t = min(max(intensity, 0.0), 1.0)
        let clamped = image.clampedToExtent()

        // Step A: Downsampled edge-preserving skin smoothing (0.5x in live preview = 4x fewer pixels for smooth 60fps).
        let smoothingScale: CGFloat = isPreview ? 0.5 : 0.75
        let invScale = 1.0 / smoothingScale
        let downsampled = clamped.transformed(by: CGAffineTransform(scaleX: smoothingScale, y: smoothingScale))

        let nr = CIFilter.noiseReduction()
        nr.inputImage = downsampled
        nr.noiseLevel = Float(0.014 + 0.028 * t)
        nr.sharpness = Float(0.50 - 0.12 * t)
        let denoised = nr.outputImage ?? downsampled

        let blurSigma = max(0.8, Double(min(extent.width, extent.height)) * 0.0040 * t * Double(smoothingScale))
        let softBlur = denoised.applyingGaussianBlur(sigma: blurSigma)
            .transformed(by: CGAffineTransform(scaleX: invScale, y: invScale))
            .cropped(to: extent)

        // Blend softened skin subtly over the crisp original so lashes, eyes, brows, and hair stay sharp without extra sharpen pass in preview.
        let smoothMixAlpha = CGFloat(0.28 + 0.28 * t)
        let alphaFilter = CIFilter.colorMatrix()
        alphaFilter.inputImage = softBlur
        alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: smoothMixAlpha)
        let softenedSkin = (alphaFilter.outputImage ?? softBlur)
            .composited(over: image)
            .cropped(to: extent)

        let refinedSkin: CIImage
        if isPreview {
            refinedSkin = softenedSkin
        } else {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = softenedSkin
            sharpen.sharpness = Float(0.16 * t)
            sharpen.radius = 1.4
            refinedSkin = (sharpen.outputImage ?? softenedSkin).cropped(to: extent)
        }

        // Step B: Natural complexion brightening + subtle warm-rosy radiance
        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = refinedSkin
        colorControls.brightness = Float(0.028 * t)
        colorControls.contrast = Float(1.0 - 0.025 * t)
        colorControls.saturation = Float(1.0 + 0.045 * t)
        var beautified = colorControls.outputImage ?? refinedSkin

        let vibrance = CIFilter.vibrance()
        vibrance.inputImage = beautified
        vibrance.amount = Float(0.09 * t)
        beautified = vibrance.outputImage ?? beautified

        let warmRosy = CIFilter.temperatureAndTint()
        warmRosy.inputImage = beautified
        warmRosy.neutral = CIVector(x: 6500, y: 0)
        warmRosy.targetNeutral = CIVector(x: CGFloat(6500.0 - 160.0 * t), y: CGFloat(-4.5 * t))
        beautified = (warmRosy.outputImage ?? beautified).cropped(to: extent)

        // If Vision tracked a face, blend full beauty inside a soft feathered portrait oval so background stays 100% crisp.
        if let face {
            let center = CGPoint(
                x: extent.origin.x + face.faceRect.midX * extent.width,
                y: extent.origin.y + face.faceRect.midY * extent.height
            )
            let faceRadius = max(face.faceRect.width * extent.width, face.faceRect.height * extent.height) * 0.72
            let radialMask = CIFilter.radialGradient()
            radialMask.center = center
            radialMask.radius0 = Float(faceRadius * 0.55)
            radialMask.radius1 = Float(faceRadius * 1.45)
            radialMask.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            radialMask.color1 = CIColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 1)
            if let maskImage = radialMask.outputImage?.cropped(to: extent) {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = beautified
                blend.backgroundImage = image
                blend.maskImage = maskImage
                if let masked = blend.outputImage?.cropped(to: extent) {
                    return masked
                }
            }
        }

        return beautified
    }
}
