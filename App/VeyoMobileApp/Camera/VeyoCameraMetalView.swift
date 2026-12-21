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
    private var isPresetRenderingEnabled: Bool = false
    private var isRendering: Bool = false
    private var isActive: Bool = false
    private var didEmitFirstPresetFrame: Bool = false
    private var presetFrameCount: Int = 0
    private var presetRenderSumMs: Double = 0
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

    public func setActive(_ active: Bool, presetRenderingEnabled: Bool = false) {
        lock.lock()
        isActive = active
        isPresetRenderingEnabled = active ? presetRenderingEnabled : false
        if !active {
            latestPixelBuffer = nil
            didEmitFirstPresetFrame = false
            presetFrameCount = 0
            presetRenderSumMs = 0
        } else if !presetRenderingEnabled {
            didEmitFirstPresetFrame = false
            presetFrameCount = 0
            presetRenderSumMs = 0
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
        isBypassingGrade: Bool
    ) {
        let shouldRenderGPU = !isBypassingGrade && (grade.isEdited || beauty.isActive)
        lock.lock()
        let wasEnabled = isPresetRenderingEnabled
        self.activeGrade = grade
        self.activeBeauty = beauty
        self.isHDREnabled = isHDREnabled
        self.isBypassingGrade = isBypassingGrade
        self.isPresetRenderingEnabled = shouldRenderGPU
        if !shouldRenderGPU || (shouldRenderGPU && !wasEnabled) {
            didEmitFirstPresetFrame = false
            presetFrameCount = 0
            presetRenderSumMs = 0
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
                image = CameraBeautyProcessor.apply(to: image, settings: beauty, face: face)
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

            _ = try? ciCtx.startTask(toRender: positioned, from: bounds, to: destination, at: .zero)
            commandBuffer.present(drawable)
            commandBuffer.commit()

            let submitMs = (CACurrentMediaTime() - tStart) * 1000.0
            var avgToLog: Double?

            lock.lock()
            if !didEmitFirstPresetFrame {
                didEmitFirstPresetFrame = true
                shouldNotifyFirstPreset = true
            }
            presetFrameCount += 1
            presetRenderSumMs += submitMs
            if presetFrameCount >= 60 {
                avgToLog = presetRenderSumMs / Double(presetFrameCount)
                presetFrameCount = 0
                presetRenderSumMs = 0
            }
            lock.unlock()

            if shouldNotifyFirstPreset {
                logger.notice("[CameraPerf] T5_preset (Metal first graded frame) submit=\(String(format: "%.1f", submitMs))ms")
            }
            if let avgToLog {
                logger.notice("[CameraPerf] Preset Metal avg submit=\(String(format: "%.2f", avgToLog))ms (60 frames)")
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
    private let visionQueue = DispatchQueue(label: "com.veyo.mobile.camera.visionFace", qos: .userInitiated)
    private var isDetecting: Bool = false
    private var lastSubmittedTime: TimeInterval = 0
    private var smoothedFace: CameraTrackedFaceGeometry?
    private var lastReportedDetected: Bool = false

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
            let detected = Self.detectPrimaryFace(in: box.buffer, timestamp: CACurrentMediaTime())
            self.commitDetection(detected)
        }
    }

    private func commitDetection(_ detected: CameraTrackedFaceGeometry?) {
        let now = CACurrentMediaTime()
        var notifyValue: Bool?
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
        callback = onFaceDetectedChange
        lock.unlock()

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
            // Vision faceContour runs from left temple (0) -> left jaw -> chin (mid) -> right jaw -> right temple (count - 1)
            let leftCheekIdx = max(0, min(count - 1, Int(Double(count - 1) * 0.20)))
            let leftJawIdx = max(0, min(count - 1, Int(Double(count - 1) * 0.34)))
            let chinIdx = count / 2
            let rightJawIdx = max(0, min(count - 1, Int(Double(count - 1) * 0.66)))
            let rightCheekIdx = max(0, min(count - 1, Int(Double(count - 1) * 0.80)))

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

        return CameraTrackedFaceGeometry(
            faceRect: box,
            faceCenter: faceCenter,
            leftCheekAnchor: leftCheek,
            rightCheekAnchor: rightCheek,
            leftJawAnchor: leftJaw,
            rightJawAnchor: rightJaw,
            chinPoint: chin,
            timestamp: timestamp
        )
    }

    private static func blend(
        previous: CameraTrackedFaceGeometry,
        next: CameraTrackedFaceGeometry,
        alpha: CGFloat
    ) -> CameraTrackedFaceGeometry {
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * alpha }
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
            timestamp: next.timestamp
        )
    }
}

// MARK: - GPU CoreImage One-Tap Beauty & Face-Slimming Processor

/// Stateless, GPU-backed CoreImage processor for natural one-tap portrait beauty and face-contour slimming.
/// Runs identically on live Metal preview frames and full-resolution captured photos.
public enum CameraBeautyProcessor {
    public static func apply(
        to input: CIImage,
        settings: CameraBeautySettings,
        face: CameraTrackedFaceGeometry?
    ) -> CIImage {
        guard settings.isActive else { return input }
        let extent = input.extent
        guard extent.width > 1, extent.height > 1 else { return input }

        var output = input

        // 1. One-Tap Face Slimming (localized inward cheek + jawline contour pinch)
        if settings.isFaceSlimEnabled, settings.faceSlimIntensity > 0.01, let face {
            output = applyFaceSlimming(to: output, extent: extent, face: face, intensity: settings.faceSlimIntensity)
        }

        // 2. One-Tap Portrait Beauty (face-masked natural skin smoothing + luminous complexion lift)
        if settings.isBeautyEnabled, settings.beautyIntensity > 0.01 {
            output = applyPortraitBeauty(to: output, extent: extent, face: face, intensity: settings.beautyIntensity)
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

        let centerPx = toPixel(face.faceCenter)
        let leftCheekPx = toPixel(face.leftCheekAnchor)
        let rightCheekPx = toPixel(face.rightCheekAnchor)
        let leftJawPx = toPixel(face.leftJawAnchor)
        let rightJawPx = toPixel(face.rightJawAnchor)
        let chinPx = toPixel(face.chinPoint)

        // Pull centers sit slightly inward from the outer contour toward the face midline so negative-scale
        // CIBumpDistortion draws the outer cheek/jaw smoothly inward without distorting eyes, nose, or lips.
        func inwardAnchor(from edge: CGPoint, toward target: CGPoint, ratio: CGFloat) -> CGPoint {
            CGPoint(
                x: edge.x + (target.x - edge.x) * ratio,
                y: edge.y + (target.y - edge.y) * ratio
            )
        }

        var working = image.clampedToExtent()

        // Upper/mid cheek taper
        let cheekRadius = Float(max(24, faceWidthPx * 0.42))
        let cheekScale = Float(-0.20 * clampedIntensity)
        let leftCheekPull = inwardAnchor(from: leftCheekPx, toward: centerPx, ratio: 0.24)
        let rightCheekPull = inwardAnchor(from: rightCheekPx, toward: centerPx, ratio: 0.24)
        working = applyBumpPinch(to: working, center: leftCheekPull, radius: cheekRadius, scale: cheekScale)
        working = applyBumpPinch(to: working, center: rightCheekPull, radius: cheekRadius, scale: cheekScale)

        // Lower jawline V-taper
        let jawRadius = Float(max(20, faceWidthPx * 0.36))
        let jawScale = Float(-0.17 * clampedIntensity)
        let jawTarget = CGPoint(x: centerPx.x, y: (centerPx.y + chinPx.y) * 0.5)
        let leftJawPull = inwardAnchor(from: leftJawPx, toward: jawTarget, ratio: 0.26)
        let rightJawPull = inwardAnchor(from: rightJawPx, toward: jawTarget, ratio: 0.26)
        working = applyBumpPinch(to: working, center: leftJawPull, radius: jawRadius, scale: jawScale)
        working = applyBumpPinch(to: working, center: rightJawPull, radius: jawRadius, scale: jawScale)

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
        intensity: Double
    ) -> CIImage {
        let t = min(max(intensity, 0.0), 1.0)
        let clamped = image.clampedToExtent()

        // Step A: Edge-preserving skin smoothing (noise reduction + soft luminous blur)
        let nr = CIFilter.noiseReduction()
        nr.inputImage = clamped
        nr.noiseLevel = Float(0.015 + 0.032 * t)
        nr.sharpness = Float(0.55 - 0.15 * t)
        let denoised = nr.outputImage ?? clamped

        let blurRadius = Float(max(1.2, min(extent.width, extent.height) * 0.0042 * t))
        let softBlur = denoised.applyingGaussianBlur(sigma: Double(blurRadius))

        // Blend soft skin layer subtly over denoised layer so pores soften while hair/eyes keep natural structure
        let smoothMixAlpha = CGFloat(0.22 + 0.26 * t)
        let alphaFilter = CIFilter.colorMatrix()
        alphaFilter.inputImage = softBlur
        alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: smoothMixAlpha)
        let softenedSkin = (alphaFilter.outputImage ?? softBlur)
            .composited(over: denoised)
            .cropped(to: extent)

        // Restore crisp eye/lash/hair micro-detail
        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = softenedSkin
        sharpen.sharpness = Float(0.22 * t)
        sharpen.radius = 1.4
        let refinedSkin = (sharpen.outputImage ?? softenedSkin).cropped(to: extent)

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
