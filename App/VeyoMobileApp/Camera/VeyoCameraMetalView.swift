@preconcurrency import AVFoundation
import CoreImage
import Metal
import os
import QuartzCore
import SwiftUI
import UIKit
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
    private var isHDREnabled: Bool = true
    private var isBypassingGrade: Bool = false
    private var isPresetRenderingEnabled: Bool = false
    private var isRendering: Bool = false
    private var isActive: Bool = false
    private var didEmitFirstPresetFrame: Bool = false
    private var presetFrameCount: Int = 0
    private var presetRenderSumMs: Double = 0

    public var onFirstPresetFrameRendered: (@Sendable () -> Void)?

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
        let hdr = isHDREnabled
        let bypassed = isBypassingGrade
        lock.unlock()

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
            isHDR: hdr,
            isBypassed: bypassed
        )
    }

    /// Updates live preset/HDR settings and triggers an immediate off-main-thread re-render when a preset is active.
    public func updateRenderConfig(
        grade: PhotoGradeSettings,
        isHDREnabled: Bool,
        isBypassingGrade: Bool
    ) {
        let shouldRenderPresets = !isBypassingGrade && grade.isEdited
        lock.lock()
        let wasEnabled = isPresetRenderingEnabled
        self.activeGrade = grade
        self.isHDREnabled = isHDREnabled
        self.isBypassingGrade = isBypassingGrade
        self.isPresetRenderingEnabled = shouldRenderPresets
        if !shouldRenderPresets || (shouldRenderPresets && !wasEnabled) {
            didEmitFirstPresetFrame = false
            presetFrameCount = 0
            presetRenderSumMs = 0
        }
        let shouldRenderNow = isActive && shouldRenderPresets && !isRendering && latestPixelBuffer != nil
        if shouldRenderNow {
            isRendering = true
        }
        lock.unlock()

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
    private var didApplyInitialRotation: Bool = false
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
        previewLayer.videoGravity = .resizeAspectFill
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
        if !didApplyInitialRotation, let conn = previewLayer.connection {
            if conn.isVideoRotationAngleSupported(90), conn.videoRotationAngle != 90 {
                conn.videoRotationAngle = 90
            }
            didApplyInitialRotation = true
        }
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
