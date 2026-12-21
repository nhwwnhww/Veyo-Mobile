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

    private static func makePerfTag(isFront: Bool, grade: PhotoGradeSettings, beauty: CameraBeautySettings, isHDR: Bool) -> String {
        let lens = isFront ? "front" : "back"
        let lookTag: String = switch beauty.selectedLook {
        case .clearGlow: "clear:"
        case .porcelainFair: "fair:"
        case .oxygenCool: "cool:"
        case .cinemaHD: "hd:"
        case nil: ""
        }
        var parts: [String] = []
        if beauty.isBeautyEnabled && beauty.beautyIntensity > 0.01 { parts.append("skin") }
        if beauty.isMakeupEnabled && beauty.makeupIntensity > 0.01 { parts.append("makeup") }
        if beauty.isFaceSlimEnabled && beauty.faceSlimIntensity > 0.01 { parts.append("warp") }
        if grade.isEdited { parts.append("preset") }
        let mode = parts.isEmpty ? "none" : parts.joined(separator: "+")
        return "\(lens)|\(lookTag)\(mode)|\(isHDR ? "HDR" : "SDR")"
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
        let perfTag = Self.makePerfTag(isFront: isFrontCamera, grade: grade, beauty: beauty, isHDR: isHDREnabled)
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

        func toImageNormalized(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: box.origin.x + pt.x * box.size.width, y: box.origin.y + pt.y * box.size.height)
        }
        func centroid(of region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let region, region.pointCount > 0 else { return nil }
            let pts = region.normalizedPoints
            let sum = pts.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
            let count = CGFloat(pts.count)
            return toImageNormalized(CGPoint(x: sum.x / count, y: sum.y / count))
        }

        let leftEyeCenter = centroid(of: primary.landmarks?.leftPupil)
            ?? centroid(of: primary.landmarks?.leftEye)
            ?? CGPoint(x: box.minX + box.width * 0.32, y: box.minY + box.height * 0.62)
        let rightEyeCenter = centroid(of: primary.landmarks?.rightPupil)
            ?? centroid(of: primary.landmarks?.rightEye)
            ?? CGPoint(x: box.maxX - box.width * 0.32, y: box.minY + box.height * 0.62)
        let interEyeDist = hypot(rightEyeCenter.x - leftEyeCenter.x, rightEyeCenter.y - leftEyeCenter.y)
        let eyeRadius = interEyeDist > 0.02 ? interEyeDist * 0.28 : box.width * 0.11

        var mouthCenter = CGPoint(x: box.midX, y: box.minY + box.height * 0.26)
        var mouthWidth = box.width * 0.34
        var mouthHeight = box.height * 0.10
        var outerLipPoints: [CGPoint] = []
        var innerLipPoints: [CGPoint] = []
        if let outer = primary.landmarks?.outerLips, outer.pointCount >= 4 {
            outerLipPoints = outer.normalizedPoints.map(toImageNormalized)
            let xs = outerLipPoints.map(\.x)
            let ys = outerLipPoints.map(\.y)
            if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                mouthCenter = CGPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
                mouthWidth = max(0.02, maxX - minX)
                mouthHeight = max(0.012, maxY - minY)
            }
        }
        if let inner = primary.landmarks?.innerLips, inner.pointCount >= 3 {
            innerLipPoints = inner.normalizedPoints.map(toImageNormalized)
        }

        let leftBlushCenter = CGPoint(
            x: leftEyeCenter.x * 0.62 + leftCheek.x * 0.38,
            y: leftEyeCenter.y * 0.52 + mouthCenter.y * 0.48
        )
        let rightBlushCenter = CGPoint(
            x: rightEyeCenter.x * 0.62 + rightCheek.x * 0.38,
            y: rightEyeCenter.y * 0.52 + mouthCenter.y * 0.48
        )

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
            leftEyeCenter: leftEyeCenter,
            rightEyeCenter: rightEyeCenter,
            eyeRadius: eyeRadius,
            leftBlushCenter: leftBlushCenter,
            rightBlushCenter: rightBlushCenter,
            mouthCenter: mouthCenter,
            mouthWidth: mouthWidth,
            mouthHeight: mouthHeight,
            outerLipPoints: outerLipPoints,
            innerLipPoints: innerLipPoints,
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
        func lerpPoints(_ prev: [CGPoint], _ next: [CGPoint]) -> [CGPoint] {
            guard prev.count == next.count, !next.isEmpty else { return next }
            return zip(prev, next).map { lerpPt($0, $1) }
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
            leftEyeCenter: lerpPt(previous.leftEyeCenter, next.leftEyeCenter),
            rightEyeCenter: lerpPt(previous.rightEyeCenter, next.rightEyeCenter),
            eyeRadius: lerp(previous.eyeRadius, next.eyeRadius),
            leftBlushCenter: lerpPt(previous.leftBlushCenter, next.leftBlushCenter),
            rightBlushCenter: lerpPt(previous.rightBlushCenter, next.rightBlushCenter),
            mouthCenter: lerpPt(previous.mouthCenter, next.mouthCenter),
            mouthWidth: lerp(previous.mouthWidth, next.mouthWidth),
            mouthHeight: lerp(previous.mouthHeight, next.mouthHeight),
            outerLipPoints: lerpPoints(previous.outerLipPoints, next.outerLipPoints),
            innerLipPoints: lerpPoints(previous.innerLipPoints, next.innerLipPoints),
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

    static inline float2 veyoEyeEnlargeOffset(float2 p, float2 center, float radius, float strength) {
        if (strength <= 0.001f || radius <= 2.0f) {
            return float2(0.0f);
        }
        float2 d = p - center;
        float r2 = dot(d, d);
        float rad2 = radius * radius;
        if (r2 >= rad2) {
            return float2(0.0f);
        }
        float q2 = r2 / rad2;
        float oneMinusQ2 = 1.0f - q2;
        float k = oneMinusQ2 * oneMinusQ2;
        return -d * (strength * k);
    }

    extern "C" {
        [[stitchable]] float2 veyoFaceSlimWarp(
            float4 leftCheek,
            float4 rightCheek,
            float4 leftJaw,
            float4 rightJaw,
            float4 cheekRadiiAndStrength,
            float4 jawRadiiAndStrength,
            float4 eyeCenters,
            float4 eyeParams,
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

            offset += veyoEyeEnlargeOffset(p, eyeCenters.xy, eyeParams.x, eyeParams.z);
            offset += veyoEyeEnlargeOffset(p, eyeCenters.zw, eyeParams.y, eyeParams.w);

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

// MARK: - Inline Metal Beauty & Eye-Brighten Kernel Cache

private final class BeautyMetalKernelCache: @unchecked Sendable {
    static let shared = BeautyMetalKernelCache()

    private let lock = NSLock()
    private var didAttemptCompile = false
    private var cachedSkinKernel: CIKernel?
    private var cachedEyeKernel: CIColorKernel?

    private static let metalSource = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static inline float3 linearToPerceptual(float3 c) {
        return pow(clamp(c, 0.0f, 1.0f), float3(1.0f / 2.2f));
    }

    static inline float3 perceptualToLinear(float3 g) {
        return pow(clamp(g, 0.0f, 1.0f), float3(2.2f));
    }

    static inline float computeYCbCrSkinProb(float3 g) {
        float luma = dot(g, float3(0.299f, 0.587f, 0.114f));
        float cb = 128.0f + (-0.168736f * g.r - 0.331264f * g.g + 0.5f * g.b) * 255.0f;
        float cr = 128.0f + (0.5f * g.r - 0.418688f * g.g - 0.081312f * g.b) * 255.0f;
        float cbW = smoothstep(72.0f, 86.0f, cb) * (1.0f - smoothstep(118.0f, 134.0f, cb));
        float crW = smoothstep(127.0f, 139.0f, cr) * (1.0f - smoothstep(166.0f, 180.0f, cr));
        float lumaW = smoothstep(0.09f, 0.22f, luma);
        return cbW * crW * lumaW;
    }

    extern "C" {
        [[stitchable]] float4 veyoSkinBilateralBeauty(
            coreimage::sampler src,
            float4 params,       // x=smoothT, y=deYellowT, z=fairT, w=microContrast
            float4 stepAndSigma, // x=stepPx, y=sigmaR, z=hasFace, w=unused
            float4 faceOval,     // xy=faceCenterPx, z=radiusX, w=radiusY
            coreimage::destination dest
        ) {
            float2 p = dest.coord();
            float4 center = src.sample(src.transform(p));
            float3 hdrExcess = max(center.rgb - float3(1.0f), float3(0.0f));
            float3 gCenter = linearToPerceptual(center.rgb);

            float faceWeight = 1.0f;
            if (stepAndSigma.z > 0.5f) {
                // Shift oval slightly downward to cover face + neck while keeping walls/clothing neutral.
                float2 rel = p - float2(faceOval.x, faceOval.y - faceOval.w * 0.14f);
                float rx = max(faceOval.z, 1.0f);
                float ry = max(faceOval.w, 1.0f);
                float d = length(float2(rel.x / rx, rel.y / ry));
                faceWeight = 1.0f - smoothstep(0.72f, 1.55f, d);
            }

            float skinProb = computeYCbCrSkinProb(gCenter);
            float skinMask = skinProb * faceWeight;
            if (skinMask <= 0.02f) {
                return center;
            }

            float smoothT = params.x;
            float deYellowT = params.y;
            float fairT = params.z;
            float microContrast = params.w;
            float stepPx = stepAndSigma.x;
            float sigmaR = max(stepAndSigma.y, 0.02f);
            float invTwoSigmaR2 = 0.5f / (sigmaR * sigmaR);

            // 13-tap 2-ring edge-preserving bilateral filter (4 inner ortho + 4 mid diag + 4 outer ortho)
            float3 accum = gCenter;
            float wSum = 1.0f;
            if (smoothT > 0.01f && stepPx > 0.25f) {
                const float2 offsets[12] = {
                    float2( 1.0f,  0.0f), float2(-1.0f,  0.0f),
                    float2( 0.0f,  1.0f), float2( 0.0f, -1.0f),
                    float2( 1.0f,  1.0f), float2(-1.0f,  1.0f),
                    float2( 1.0f, -1.0f), float2(-1.0f, -1.0f),
                    float2( 2.2f,  0.0f), float2(-2.2f,  0.0f),
                    float2( 0.0f,  2.2f), float2( 0.0f, -2.2f)
                };
                const float spatialW[12] = {
                    0.82f, 0.82f, 0.82f, 0.82f,
                    0.56f, 0.56f, 0.56f, 0.56f,
                    0.34f, 0.34f, 0.34f, 0.34f
                };
                for (int i = 0; i < 12; ++i) {
                    float2 sp = p + offsets[i] * stepPx;
                    float3 gs = linearToPerceptual(src.sample(src.transform(sp)).rgb);
                    float3 diff = gs - gCenter;
                    float rangeW = exp(-dot(diff, diff) * invTwoSigmaR2);
                    float w = spatialW[i] * rangeW;
                    accum += gs * w;
                    wSum += w;
                }
            }
            float3 gSmooth = accum / wSum;
            float smoothMix = clamp(skinMask * (0.38f + 0.52f * smoothT), 0.0f, 0.92f);
            float3 gOut = mix(gCenter, gSmooth, smoothMix);

            // Skin-only porcelain shadow/midtone lift
            float liftAmt = fairT * skinMask;
            gOut += (0.20f * liftAmt) * gOut * (1.0f - gOut) * 1.45f + (0.026f * liftAmt) * (1.0f - gOut);

            // Skin-only de-yellow & cool-rosy separation (background wall stays 100% color-accurate)
            float dy = deYellowT * skinMask;
            gOut.r += 0.014f * dy * (1.0f - gOut.r);
            gOut.g -= 0.018f * dy * gOut.g;
            gOut.b += 0.036f * dy * (1.0f - gOut.b);
            float lumaOut = dot(gOut, float3(0.299f, 0.587f, 0.114f));
            gOut = mix(float3(lumaOut), gOut, 1.0f - 0.10f * dy);

            if (microContrast > 0.005f) {
                float cAmt = microContrast * skinMask * 0.18f;
                float3 sCurve = gOut * gOut * (3.0f - 2.0f * gOut);
                gOut = mix(gOut, sCurve, cAmt);
            }

            float3 linearOut = perceptualToLinear(gOut) + hdrExcess;
            return float4(linearOut, center.a);
        }

        [[stitchable]] float4 veyoEyeBrighten(
            coreimage::sample_t s,
            float4 eyeCenters,  // xy=leftEyePx, zw=rightEyePx
            float4 eyeParams,   // x=radiusPx, y=strength, z=unused, w=unused
            coreimage::destination dest
        ) {
            float strength = eyeParams.y;
            float rad = max(eyeParams.x, 1.0f);
            if (strength <= 0.005f) {
                return s;
            }
            float2 p = dest.coord();
            float dL = length(p - eyeCenters.xy) / rad;
            float dR = length(p - eyeCenters.zw) / rad;
            float d = min(dL, dR);
            if (d >= 1.0f) {
                return s;
            }
            float mask = (1.0f - smoothstep(0.35f, 1.0f, d)) * strength;

            float3 hdrExcess = max(s.rgb - float3(1.0f), float3(0.0f));
            float3 g = linearToPerceptual(s.rgb);
            float luma = dot(g, float3(0.299f, 0.587f, 0.114f));

            float scleraW = smoothstep(0.38f, 0.72f, luma);
            float pupilW = 1.0f - smoothstep(0.08f, 0.30f, luma);
            g += float3(0.06f, 0.065f, 0.085f) * (scleraW * mask);
            g *= (1.0f - 0.14f * pupilW * mask);

            return float4(perceptualToLinear(g) + hdrExcess, s.a);
        }
    }
    """

    private func compileIfNeededLocked() {
        guard !didAttemptCompile else { return }
        didAttemptCompile = true
        guard let kernels = try? CIKernel.kernels(withMetalString: Self.metalSource) else { return }
        cachedSkinKernel = kernels.first { $0.name == "veyoSkinBilateralBeauty" }
        cachedEyeKernel = kernels.compactMap { $0 as? CIColorKernel }.first { $0.name == "veyoEyeBrighten" }
    }

    func skinBilateralKernel() -> CIKernel? {
        lock.lock()
        defer { lock.unlock() }
        compileIfNeededLocked()
        return cachedSkinKernel
    }

    func eyeBrightenKernel() -> CIColorKernel? {
        lock.lock()
        defer { lock.unlock() }
        compileIfNeededLocked()
        return cachedEyeKernel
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

        let masterScale = settings.selectedLook != nil ? min(max(settings.masterIntensity, 0.0), 1.0) : 1.0
        guard masterScale > 0.01 else { return input }
        let recipe = settings.effectiveRecipe

        var output = input

        // 1. One-Tap Face Slimming + Subtle Natural Eye Enlarge (single-pass Metal CIWarpKernel with pose attenuation)
        if settings.isFaceSlimEnabled, settings.faceSlimIntensity > 0.01, let face {
            let effectiveSlim = min(1.0, settings.faceSlimIntensity * masterScale * (0.55 + 0.65 * recipe.faceSlimStrength))
            let effectiveEyeEnlarge = min(0.22, settings.faceSlimIntensity * masterScale * recipe.eyeEnlargeStrength)
            output = applyFaceSlimming(
                to: output,
                extent: extent,
                face: face,
                slimIntensity: effectiveSlim,
                eyeEnlargeIntensity: effectiveEyeEnlarge
            )
        }

        // 2. Beauty v2 Skin Quality: YCbCr skin-masked 13-tap bilateral Metal CIKernel + skin-only cool-fair/de-yellow
        if settings.isBeautyEnabled, settings.beautyIntensity > 0.01 {
            let beautyScale = min(1.0, settings.beautyIntensity * masterScale)
            output = applyPortraitBeauty(
                to: output,
                extent: extent,
                face: face,
                recipe: recipe,
                scale: beautyScale,
                isPreview: isPreview
            )
        }

        // 3. Beauty v2 Micro-Makeup Layer: Under-eye lift, apple-cheek blush, teeth-safe polygon lip tint + water-gloss, live eye brighten
        if settings.isMakeupEnabled, settings.makeupIntensity > 0.01, let face {
            let makeupScale = min(1.0, settings.makeupIntensity * masterScale)
            output = applyLandmarkMicroMakeup(
                to: output,
                extent: extent,
                face: face,
                recipe: recipe,
                scale: makeupScale,
                isPreview: isPreview
            )
        }

        return output.cropped(to: extent)
    }

    private static func applyFaceSlimming(
        to image: CIImage,
        extent: CGRect,
        face: CameraTrackedFaceGeometry,
        slimIntensity: Double,
        eyeEnlargeIntensity: Double
    ) -> CIImage {
        let clampedIntensity = min(max(slimIntensity, 0.0), 1.0)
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

        // Fused subtle eye enlargement inside the same single warp pass
        let leftEyePx = toPixel(face.leftEyeCenter)
        let rightEyePx = toPixel(face.rightEyeCenter)
        let eyeRadPx = max(14.0, face.eyeRadius * extent.width * 1.45)
        let clampedEye = min(max(eyeEnlargeIntensity, 0.0), 0.22)
        let leftEyeStr = CGFloat(clampedEye) * face.leftSideWeight
        let rightEyeStr = CGFloat(clampedEye) * face.rightSideWeight
        let maxEyeDisp = max(leftEyeStr, rightEyeStr) * eyeRadPx

        let maxStr = max(max(leftCheekStr, rightCheekStr), max(leftJawStr, rightJawStr))
        guard max(maxStr, maxEyeDisp) > 0.05 else { return image }

        let cheekRIn = max(24.0, halfFaceWidth * 0.80)
        let cheekROut = max(halfFaceWidth * 0.50, max(leftCheekStr, rightCheekStr) * 3.6)
        let jawRIn = max(20.0, halfFaceWidth * 0.72)
        let jawROut = max(halfFaceWidth * 0.46, max(leftJawStr, rightJawStr) * 3.6)

        if let warpKernel = FaceSlimWarpKernelCache.shared.kernel() {
            let clamped = image.clampedToExtent()
            let roiPad = max(maxStr, maxEyeDisp) + 4.0
            let args: [Any] = [
                CIVector(x: leftCheekPx.x, y: leftCheekPx.y, z: cheekTarget.x, w: cheekTarget.y),
                CIVector(x: rightCheekPx.x, y: rightCheekPx.y, z: cheekTarget.x, w: cheekTarget.y),
                CIVector(x: leftJawPx.x, y: leftJawPx.y, z: jawTarget.x, w: jawTarget.y),
                CIVector(x: rightJawPx.x, y: rightJawPx.y, z: jawTarget.x, w: jawTarget.y),
                CIVector(x: cheekRIn, y: cheekROut, z: leftCheekStr, w: rightCheekStr),
                CIVector(x: jawRIn, y: jawROut, z: leftJawStr, w: rightJawStr),
                CIVector(x: leftEyePx.x, y: leftEyePx.y, z: rightEyePx.x, w: rightEyePx.y),
                CIVector(x: eyeRadPx, y: eyeRadPx, z: leftEyeStr, w: rightEyeStr)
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
        recipe: CameraBeautyRecipe,
        scale: Double,
        isPreview: Bool
    ) -> CIImage {
        let smoothT = min(1.0, scale * recipe.smoothStrength)
        let deYellowT = min(1.0, scale * recipe.deYellowCoolShift)
        let fairT = min(1.0, scale * recipe.fairnessLift)
        let clamped = image.clampedToExtent()

        // Preferred path: single-pass inline Metal YCbCr skin-masked 13-tap bilateral filter + skin-only cool-fair de-yellow.
        if let skinKernel = BeautyMetalKernelCache.shared.skinBilateralKernel() {
            let minSide = min(extent.width, extent.height)
            let stepPx = min(max(minSide * 0.0022, 1.4), 5.5)
            let sigmaR = 0.055 + 0.045 * smoothT
            let hasFace: CGFloat = face != nil ? 1.0 : 0.0
            let ovalX = face.map { extent.origin.x + $0.faceRect.midX * extent.width } ?? extent.midX
            let ovalY = face.map { extent.origin.y + $0.faceRect.midY * extent.height } ?? extent.midY
            let ovalRx = face.map { max(24.0, $0.faceRect.width * extent.width * 0.82) } ?? extent.width
            let ovalRy = face.map { max(28.0, $0.faceRect.height * extent.height * 0.95) } ?? extent.height
            let roiPad = ceil(stepPx * 2.35) + 2.0

            if var result = skinKernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect.insetBy(dx: -roiPad, dy: -roiPad) },
                arguments: [
                    clamped,
                    CIVector(x: smoothT, y: deYellowT, z: fairT, w: recipe.microContrast * scale),
                    CIVector(x: stepPx, y: sigmaR, z: hasFace, w: 0),
                    CIVector(x: ovalX, y: ovalY, z: ovalRx, w: ovalRy)
                ]
            )?.cropped(to: extent) {
                if !isPreview && recipe.microContrast > 0.05 {
                    let sharpen = CIFilter.sharpenLuminance()
                    sharpen.inputImage = result
                    sharpen.sharpness = Float(0.18 + 0.16 * recipe.microContrast * scale)
                    sharpen.radius = 1.3
                    result = (sharpen.outputImage ?? result).cropped(to: extent)
                }
                return result
            }
        }

        // Fallback CoreImage path if dynamic stitchable Metal libraries are unavailable.
        let smoothingScale: CGFloat = isPreview ? 0.5 : 0.75
        let invScale = 1.0 / smoothingScale
        let downsampled = clamped.transformed(by: CGAffineTransform(scaleX: smoothingScale, y: smoothingScale))

        let nr = CIFilter.noiseReduction()
        nr.inputImage = downsampled
        nr.noiseLevel = Float(0.014 + 0.032 * smoothT)
        nr.sharpness = Float(0.58 - 0.14 * smoothT)
        let denoised = nr.outputImage ?? downsampled

        let blurSigma = max(0.8, Double(min(extent.width, extent.height)) * 0.0034 * smoothT * Double(smoothingScale))
        let softBlur = denoised.applyingGaussianBlur(sigma: blurSigma)
            .transformed(by: CGAffineTransform(scaleX: invScale, y: invScale))
            .cropped(to: extent)

        // Mix softened skin over crisp original so lashes, brows, and hair stay sharp.
        let smoothMixAlpha = CGFloat(0.22 + 0.28 * smoothT)
        let alphaFilter = CIFilter.colorMatrix()
        alphaFilter.inputImage = softBlur
        alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: smoothMixAlpha)
        let softenedSkin = (alphaFilter.outputImage ?? softBlur)
            .composited(over: image)
            .cropped(to: extent)

        // Step B: Shadow & midtone lift (clears indoor overhead muddiness without clipping highlights)
        let shadowLift = CIFilter.highlightShadowAdjust()
        shadowLift.inputImage = softenedSkin
        shadowLift.shadowAmount = Float(0.16 + 0.34 * fairT)
        shadowLift.highlightAmount = Float(1.0 - 0.06 * fairT)
        var toned = (shadowLift.outputImage ?? softenedSkin).cropped(to: extent)

        // Step C: De-yellow cool-pink porcelain shift (moves AWAY from indoor yellow-olive cast)
        let deYellow = CIFilter.temperatureAndTint()
        deYellow.inputImage = toned
        deYellow.neutral = CIVector(x: 6500, y: 0)
        deYellow.targetNeutral = CIVector(
            x: CGFloat(6500.0 + 420.0 * deYellowT),
            y: CGFloat(-9.5 * deYellowT)
        )
        toned = (deYellow.outputImage ?? toned).cropped(to: extent)

        // Step D: Clean fair luminance & restrained micro-contrast
        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = toned
        colorControls.brightness = Float(0.032 * fairT)
        colorControls.contrast = Float(1.0 + 0.04 * recipe.microContrast * scale - 0.02 * fairT)
        colorControls.saturation = Float(1.0 - 0.06 * deYellowT + 0.04 * recipe.microContrast * scale)
        var beautified = (colorControls.outputImage ?? toned).cropped(to: extent)

        if !isPreview {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = beautified
            sharpen.sharpness = Float(0.22 + 0.18 * recipe.microContrast * scale)
            sharpen.radius = 1.3
            beautified = (sharpen.outputImage ?? beautified).cropped(to: extent)
        }

        // If Vision tracked a face, blend full beauty inside a soft feathered portrait oval so background stays natural & crisp.
        if let face {
            let center = CGPoint(
                x: extent.origin.x + face.faceRect.midX * extent.width,
                y: extent.origin.y + face.faceRect.midY * extent.height
            )
            let faceRadius = max(face.faceRect.width * extent.width, face.faceRect.height * extent.height) * 0.78
            let radialMask = CIFilter.radialGradient()
            radialMask.center = center
            radialMask.radius0 = Float(faceRadius * 0.62)
            radialMask.radius1 = Float(faceRadius * 1.55)
            radialMask.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            radialMask.color1 = CIColor(red: 0.16, green: 0.16, blue: 0.16, alpha: 1)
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

    // MARK: - Stage 3: Landmark-Guided Micro-Makeup (Lip Tint, Apple Blush, Under-Eye Lift & Eye Brighten)

    private static func applyLandmarkMicroMakeup(
        to image: CIImage,
        extent: CGRect,
        face: CameraTrackedFaceGeometry,
        recipe: CameraBeautyRecipe,
        scale: Double,
        isPreview: Bool
    ) -> CIImage {
        let faceWidthPx = face.faceRect.width * extent.width
        guard faceWidthPx > 28 else { return image }

        func toPixel(_ norm: CGPoint) -> CGPoint {
            CGPoint(
                x: extent.origin.x + norm.x * extent.width,
                y: extent.origin.y + norm.y * extent.height
            )
        }

        var working = image

        // 3A. Under-eye dark-circle softening
        let underEyeT = min(1.0, scale * recipe.underEyeLiftStrength)
        if underEyeT > 0.02 {
            let offsetY = faceWidthPx * 0.11
            let leftUnder = CGPoint(x: toPixel(face.leftEyeCenter).x, y: toPixel(face.leftEyeCenter).y - offsetY)
            let rightUnder = CGPoint(x: toPixel(face.rightEyeCenter).x, y: toPixel(face.rightEyeCenter).y - offsetY)
            let underRad = Float(max(12, faceWidthPx * 0.18))
            let liftColor = CIColor(red: 1.0, green: 0.96, blue: 0.96, alpha: CGFloat(0.14 * underEyeT))
            working = compositeRadialSoftLight(over: working, extent: extent, center: leftUnder, innerRadius: underRad * 0.25, outerRadius: underRad, color: liftColor)
            working = compositeRadialSoftLight(over: working, extent: extent, center: rightUnder, innerRadius: underRad * 0.25, outerRadius: underRad, color: liftColor)
        }

        // 3B. Apple-of-cheek diffused rosy blush
        let blushT = min(1.0, scale * recipe.blushStrength)
        if blushT > 0.02 {
            let blushRad = Float(max(18, faceWidthPx * 0.26))
            let blushColor = CIColor(
                red: CGFloat(recipe.blushRGB.0),
                green: CGFloat(recipe.blushRGB.1),
                blue: CGFloat(recipe.blushRGB.2),
                alpha: CGFloat(0.28 * blushT)
            )
            working = compositeRadialSoftLight(over: working, extent: extent, center: toPixel(face.leftBlushCenter), innerRadius: blushRad * 0.18, outerRadius: blushRad, color: blushColor)
            working = compositeRadialSoftLight(over: working, extent: extent, center: toPixel(face.rightBlushCenter), innerRadius: blushRad * 0.18, outerRadius: blushRad, color: blushColor)
        }

        // 3C. Teeth-safe feathered polygon lip tint + subtle lower-lip water-gloss highlight
        let lipT = min(1.0, scale * recipe.lipStrength)
        if lipT > 0.02 {
            let lipColor = CIColor(
                red: CGFloat(recipe.lipRGB.0),
                green: CGFloat(recipe.lipRGB.1),
                blue: CGFloat(recipe.lipRGB.2),
                alpha: CGFloat(0.54 * lipT)
            )
            if face.outerLipPoints.count >= 4,
               let lipMaskResult = buildFeatheredLipMask(
                outerPoints: face.outerLipPoints,
                innerPoints: face.innerLipPoints,
                mouthWidth: face.mouthWidth,
                mouthHeight: face.mouthHeight,
                extent: extent
               ) {
                // Soft-light tint + restrained direct translucent tint strictly inside the lip polygon
                let solidLip = CIImage(color: lipColor).cropped(to: extent)
                let softBlend = CIFilter.softLightBlendMode()
                softBlend.inputImage = solidLip
                softBlend.backgroundImage = working
                var tinted = (softBlend.outputImage ?? working).cropped(to: extent)

                let directTint = CIImage(color: CIColor(
                    red: lipColor.red,
                    green: lipColor.green,
                    blue: lipColor.blue,
                    alpha: CGFloat(0.14 * lipT)
                )).cropped(to: extent)
                tinted = directTint.composited(over: tinted).cropped(to: extent)

                let maskBlend = CIFilter.blendWithMask()
                maskBlend.inputImage = tinted
                maskBlend.backgroundImage = working
                maskBlend.maskImage = lipMaskResult.mask
                working = (maskBlend.outputImage ?? working).cropped(to: extent)

                // Subtle lower-lip water-gloss specular highlight masked strictly inside lips
                let mouthW = max(16.0, face.mouthWidth * extent.width)
                let mouthH = max(8.0, face.mouthHeight * extent.height)
                let glossGrad = CIFilter.radialGradient()
                glossGrad.center = .zero
                glossGrad.radius0 = 0.0
                glossGrad.radius1 = 1.0
                glossGrad.color0 = CIColor(red: 1.0, green: 0.98, blue: 1.0, alpha: CGFloat(0.24 * lipT))
                glossGrad.color1 = CIColor(red: 1.0, green: 0.98, blue: 1.0, alpha: 0.0)
                if let unitGloss = glossGrad.outputImage {
                    let gx = max(4.0, mouthW * 0.24)
                    let gy = max(2.5, mouthH * 0.16)
                    let glossTransform = CGAffineTransform(
                        translationX: lipMaskResult.highlightCenter.x,
                        y: lipMaskResult.highlightCenter.y
                    ).scaledBy(x: gx, y: gy)
                    let glossOverlay = unitGloss.transformed(by: glossTransform).cropped(to: extent)
                    let screen = CIFilter.screenBlendMode()
                    screen.inputImage = glossOverlay
                    screen.backgroundImage = working
                    if let glossed = screen.outputImage?.cropped(to: extent) {
                        let glossMaskBlend = CIFilter.blendWithMask()
                        glossMaskBlend.inputImage = glossed
                        glossMaskBlend.backgroundImage = working
                        glossMaskBlend.maskImage = lipMaskResult.mask
                        working = (glossMaskBlend.outputImage ?? working).cropped(to: extent)
                    }
                }
            } else {
                let mouthPx = toPixel(face.mouthCenter)
                let mouthW = max(16.0, face.mouthWidth * extent.width)
                let mouthH = max(8.0, face.mouthHeight * extent.height)
                working = compositeEllipticalSoftLight(over: working, extent: extent, center: mouthPx, radiusX: mouthW * 0.56, radiusY: mouthH * 0.62, color: lipColor)
            }
        }

        // 3D. Live sclera/pupil eye brightening (single-pass Metal CIColorKernel) + still-capture unsharp crispness
        let eyeT = min(1.0, scale * recipe.eyeBrightenStrength)
        if eyeT > 0.02 {
            let leftEyePx = toPixel(face.leftEyeCenter)
            let rightEyePx = toPixel(face.rightEyeCenter)
            let eyeRad = max(12.0, face.eyeRadius * extent.width * 1.15)
            if let eyeKernel = BeautyMetalKernelCache.shared.eyeBrightenKernel(),
               let brightened = eyeKernel.apply(
                extent: extent,
                arguments: [
                    working,
                    CIVector(x: leftEyePx.x, y: leftEyePx.y, z: rightEyePx.x, w: rightEyePx.y),
                    CIVector(x: eyeRad, y: eyeT, z: 0, w: 0)
                ]
               ) {
                working = brightened.cropped(to: extent)
            }
            if !isPreview {
                let crisp = CIFilter.unsharpMask()
                crisp.inputImage = working
                crisp.intensity = Float(0.36 * eyeT)
                crisp.radius = 1.5
                if let crispedEyes = crisp.outputImage?.cropped(to: extent) {
                    working = blendLocalizedCircle(foreground: crispedEyes, background: working, extent: extent, center: leftEyePx, radius: Float(eyeRad))
                    working = blendLocalizedCircle(foreground: crispedEyes, background: working, extent: extent, center: rightEyePx, radius: Float(eyeRad))
                }
            }
        }

        return working.cropped(to: extent)
    }

    private static func buildFeatheredLipMask(
        outerPoints: [CGPoint],
        innerPoints: [CGPoint],
        mouthWidth: CGFloat,
        mouthHeight: CGFloat,
        extent: CGRect
    ) -> (mask: CIImage, highlightCenter: CGPoint)? {
        guard outerPoints.count >= 4 else { return nil }
        let pxOuter = outerPoints.map {
            CGPoint(x: extent.origin.x + $0.x * extent.width, y: extent.origin.y + $0.y * extent.height)
        }
        guard let minX = pxOuter.map(\.x).min(),
              let maxX = pxOuter.map(\.x).max(),
              let minY = pxOuter.map(\.y).min(),
              let maxY = pxOuter.map(\.y).max() else {
            return nil
        }

        let padX = max(6.0, (maxX - minX) * 0.18)
        let padY = max(6.0, (maxY - minY) * 0.30)
        let rawBounds = CGRect(
            x: minX - padX,
            y: minY - padY,
            width: (maxX - minX) + padX * 2.0,
            height: (maxY - minY) + padY * 2.0
        )
        let bounds = rawBounds.intersection(extent)
        guard !bounds.isNull, bounds.width > 4, bounds.height > 4 else { return nil }

        let texSize = 128
        guard let ctx = CGContext(
            data: nil,
            width: texSize,
            height: texSize,
            bitsPerComponent: 8,
            bytesPerRow: texSize,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: texSize, height: texSize))

        func mapPoint(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: (p.x - bounds.origin.x) / bounds.width * CGFloat(texSize),
                y: (p.y - bounds.origin.y) / bounds.height * CGFloat(texSize)
            )
        }

        // Fill outer lip contour white
        ctx.beginPath()
        let firstOuter = mapPoint(pxOuter[0])
        ctx.move(to: firstOuter)
        for pt in pxOuter.dropFirst() {
            ctx.addLine(to: mapPoint(pt))
        }
        ctx.closePath()
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fillPath()

        // Subtract inner lip opening when smiling with open mouth so teeth stay 100% un-tinted
        if innerPoints.count >= 3 {
            let innerYs = innerPoints.map(\.y)
            let innerH = (innerYs.max() ?? 0) - (innerYs.min() ?? 0)
            let mouthAspect = mouthHeight / max(0.001, mouthWidth)
            let isOpenMouth = (mouthAspect > 0.30) || (innerH > mouthHeight * 0.16)
            if isOpenMouth {
                let pxInner = innerPoints.map {
                    CGPoint(x: extent.origin.x + $0.x * extent.width, y: extent.origin.y + $0.y * extent.height)
                }
                ctx.beginPath()
                ctx.move(to: mapPoint(pxInner[0]))
                for pt in pxInner.dropFirst() {
                    ctx.addLine(to: mapPoint(pt))
                }
                ctx.closePath()
                ctx.setFillColor(gray: 0.0, alpha: 1.0)
                ctx.fillPath()
            }
        }

        guard let cgMask = ctx.makeImage() else { return nil }
        let texRect = CGRect(x: 0, y: 0, width: texSize, height: texSize)
        let blurred = CIImage(cgImage: cgMask)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 2.5)
            .cropped(to: texRect)
        let placed = blurred.transformed(
            by: CGAffineTransform(translationX: bounds.origin.x, y: bounds.origin.y)
                .scaledBy(x: bounds.width / CGFloat(texSize), y: bounds.height / CGFloat(texSize))
        )
        let fullMask = placed.composited(over: CIImage(color: .black).cropped(to: extent)).cropped(to: extent)

        // Position lower-lip gloss slightly below mouth center toward lower lip midpoint
        let midX = (minX + maxX) * 0.5
        let highlightY = minY + (maxY - minY) * 0.24
        return (mask: fullMask, highlightCenter: CGPoint(x: midX, y: highlightY))
    }

    private static func compositeRadialSoftLight(
        over background: CIImage,
        extent: CGRect,
        center: CGPoint,
        innerRadius: Float,
        outerRadius: Float,
        color: CIColor
    ) -> CIImage {
        let grad = CIFilter.radialGradient()
        grad.center = center
        grad.radius0 = innerRadius
        grad.radius1 = outerRadius
        grad.color0 = color
        grad.color1 = CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0)
        guard let overlay = grad.outputImage?.cropped(to: extent) else { return background }
        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = overlay
        blend.backgroundImage = background
        return (blend.outputImage ?? background).cropped(to: extent)
    }

    private static func compositeEllipticalSoftLight(
        over background: CIImage,
        extent: CGRect,
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        color: CIColor
    ) -> CIImage {
        guard radiusX > 2, radiusY > 2 else { return background }
        let unitGrad = CIFilter.radialGradient()
        unitGrad.center = .zero
        unitGrad.radius0 = 0.25
        unitGrad.radius1 = 1.0
        unitGrad.color0 = color
        unitGrad.color1 = CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0)
        guard let unit = unitGrad.outputImage else { return background }
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: radiusX, y: radiusY)
        let ellipseOverlay = unit.transformed(by: transform).cropped(to: extent)
        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = ellipseOverlay
        blend.backgroundImage = background
        return (blend.outputImage ?? background).cropped(to: extent)
    }

    private static func blendLocalizedCircle(
        foreground: CIImage,
        background: CIImage,
        extent: CGRect,
        center: CGPoint,
        radius: Float
    ) -> CIImage {
        let mask = CIFilter.radialGradient()
        mask.center = center
        mask.radius0 = radius * 0.45
        mask.radius1 = radius
        mask.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        mask.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let maskImg = mask.outputImage?.cropped(to: extent) else { return background }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = foreground
        blend.backgroundImage = background
        blend.maskImage = maskImg
        return (blend.outputImage ?? background).cropped(to: extent)
    }
}
