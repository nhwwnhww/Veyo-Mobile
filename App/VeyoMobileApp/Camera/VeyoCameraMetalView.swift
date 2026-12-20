import CoreImage
import Metal
import QuartzCore
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

/// Zero-latency, off-main-thread Metal/CoreImage renderer writing camera frames directly to `CAMetalLayer`.
/// Uses a dedicated camera `MTLCommandQueue` and `CIContext` with `cacheIntermediates = false`
/// to prevent memory bloat, lock contention, and GC stutters during sustained 30/60fps live preview.
public final class CameraMetalPreviewState: @unchecked Sendable {
    private let lock = NSLock()
    private let photoEngine: PhotoEngine
    private let commandQueue: MTLCommandQueue?
    private let cameraCIContext: CIContext
    private let displayP3ColorSpace: CGColorSpace
    private let extendedLinearP3ColorSpace: CGColorSpace
    private let configRenderQueue = DispatchQueue(label: "com.veyo.mobile.camera.configRender", qos: .userInteractive)

    private weak var metalLayer: CAMetalLayer?
    private var drawableSize: CGSize = .zero
    private var colorPixelFormat: MTLPixelFormat = .rgba16Float
    private var latestPixelBuffer: CVPixelBuffer?
    private var activeGrade: PhotoGradeSettings = .default
    private var isHDREnabled: Bool = true
    private var isBypassingGrade: Bool = false
    private var isRendering: Bool = false
    private var isActive: Bool = false
    private var didEmitFirstFrame: Bool = false

    public var onFirstFrameRendered: (@Sendable () -> Void)?

    public init(photoEngine: PhotoEngine) {
        self.photoEngine = photoEngine
        let queue = photoEngine.metalDevice.makeCommandQueue()
        self.commandQueue = queue
        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let extendedP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.displayP3ColorSpace = displayP3
        self.extendedLinearP3ColorSpace = extendedP3

        let ciOptions: [CIContextOption: Any] = [
            .workingColorSpace: extendedP3,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .priorityRequestLow: false
        ]
        if let queue {
            self.cameraCIContext = CIContext(mtlCommandQueue: queue, options: ciOptions)
        } else {
            self.cameraCIContext = CIContext(mtlDevice: photoEngine.metalDevice, options: ciOptions)
        }
    }

    public func setActive(_ active: Bool) {
        lock.lock()
        isActive = active
        if active {
            didEmitFirstFrame = false
        } else {
            latestPixelBuffer = nil
        }
        lock.unlock()
    }

    @MainActor
    public func attach(layer: CAMetalLayer, drawableSize: CGSize, pixelFormat: MTLPixelFormat) {
        lock.lock()
        self.metalLayer = layer
        self.drawableSize = drawableSize
        self.colorPixelFormat = pixelFormat
        let shouldRenderNow = isActive && !isRendering && latestPixelBuffer != nil
        if shouldRenderNow {
            isRendering = true
        }
        lock.unlock()

        // If a frame already arrived before layoutSubviews completed, present it immediately.
        guard shouldRenderNow else { return }
        configRenderQueue.async { [weak self] in
            self?.renderLatestBufferedFrameOnConfigQueue()
        }
    }

    /// Called directly from `AVCaptureVideoDataOutput`'s high-priority background queue.
    /// Renders directly to `CAMetalLayer` off the main thread for ultra-low glass-to-glass latency.
    public func updatePixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        guard isActive else {
            lock.unlock()
            return
        }
        latestPixelBuffer = pixelBuffer
        if isRendering {
            // Drop frame if GPU submission is currently busy to prevent latency buildup.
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

    /// Updates live preset/HDR settings and triggers an immediate off-main-thread re-render.
    public func updateRenderConfig(
        grade: PhotoGradeSettings,
        isHDREnabled: Bool,
        isBypassingGrade: Bool
    ) {
        lock.lock()
        self.activeGrade = grade
        self.isHDREnabled = isHDREnabled
        self.isBypassingGrade = isBypassingGrade
        let shouldRenderNow = isActive && !isRendering && latestPixelBuffer != nil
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
        let buffer = latestPixelBuffer
        let layer = metalLayer
        let size = drawableSize
        let pixelFormat = colorPixelFormat
        let grade = activeGrade
        let hdr = isHDREnabled
        let bypassed = isBypassingGrade
        lock.unlock()

        guard active, let buffer else { return }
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
              let commandQueue,
              drawableSize.width > 1,
              drawableSize.height > 1 else {
            return
        }

        var shouldNotifyFirstFrame = false
        autoreleasepool {
            guard let drawable = layer.nextDrawable(),
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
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

            _ = try? cameraCIContext.startTask(toRender: positioned, from: bounds, to: destination, at: .zero)
            commandBuffer.present(drawable)
            commandBuffer.commit()

            lock.lock()
            if !didEmitFirstFrame {
                didEmitFirstFrame = true
                shouldNotifyFirstFrame = true
            }
            lock.unlock()
        }

        if shouldNotifyFirstFrame {
            onFirstFrameRendered?()
        }
    }
}

/// Native `CAMetalLayer`-backed UIView for zero-overhead, full-bleed camera preview.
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

    private func syncDrawableGeometry() {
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

/// Real-time zero-latency Metal camera viewfinder powered by `PhotoEngine` with optional EDR/HDR display.
struct VeyoCameraMetalView: UIViewRepresentable {
    let photoEngine: PhotoEngine
    let previewState: CameraMetalPreviewState
    let isHDREnabled: Bool

    func makeUIView(context: Context) -> CameraMetalLayerView {
        CameraMetalLayerView(
            device: photoEngine.metalDevice,
            previewState: previewState,
            isHDREnabled: isHDREnabled
        )
    }

    func updateUIView(_ uiView: CameraMetalLayerView, context: Context) {
        uiView.applyHDRConfiguration(isHDREnabled)
    }
}
