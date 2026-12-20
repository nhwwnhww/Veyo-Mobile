import CoreImage
import Metal
import QuartzCore
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

/// Zero-latency, off-main-thread Metal/CoreImage renderer writing camera frames directly to `CAMetalLayer`.
public final class CameraMetalPreviewState: @unchecked Sendable {
    private let lock = NSLock()
    private let photoEngine: PhotoEngine
    private let commandQueue: MTLCommandQueue?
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

    public init(photoEngine: PhotoEngine) {
        self.photoEngine = photoEngine
        self.commandQueue = photoEngine.metalDevice.makeCommandQueue()
        self.displayP3ColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.extendedLinearP3ColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? CGColorSpaceCreateDeviceRGB()
    }

    @MainActor
    public func attach(layer: CAMetalLayer, drawableSize: CGSize, pixelFormat: MTLPixelFormat) {
        lock.lock()
        self.metalLayer = layer
        self.drawableSize = drawableSize
        self.colorPixelFormat = pixelFormat
        lock.unlock()
    }

    @MainActor
    public func updateDrawableSize(_ size: CGSize, pixelFormat: MTLPixelFormat) {
        lock.lock()
        self.drawableSize = size
        self.colorPixelFormat = pixelFormat
        lock.unlock()
    }

    /// Called directly from `AVCaptureVideoDataOutput`'s high-priority background queue.
    /// Renders directly to `CAMetalLayer` off the main thread for ultra-low glass-to-glass latency.
    public func updatePixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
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
        let buffer = latestPixelBuffer
        let alreadyBusy = isRendering
        if !alreadyBusy && buffer != nil {
            isRendering = true
        }
        let layer = metalLayer
        let size = drawableSize
        let pixelFormat = colorPixelFormat
        lock.unlock()

        guard !alreadyBusy, let buffer else { return }
        configRenderQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.isRendering = false
                self.lock.unlock()
            }
            self.render(
                pixelBuffer: buffer,
                into: layer,
                drawableSize: size,
                pixelFormat: pixelFormat,
                grade: grade,
                isHDR: isHDREnabled,
                isBypassed: isBypassingGrade
            )
        }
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

            _ = try? photoEngine.ciContext.startTask(toRender: positioned, from: bounds, to: destination, at: .zero)
            commandBuffer.present(drawable)
            commandBuffer.commit()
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
        mLayer.contentsScale = UIScreen.main.scale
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
        let scale = window?.screen.scale ?? UIScreen.main.scale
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
