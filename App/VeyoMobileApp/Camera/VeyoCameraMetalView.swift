import CoreImage
import Metal
import MetalKit
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

/// Thread-safe bridge carrying the latest camera CVPixelBuffer and live preset grade into `MTKView`.
public final class CameraMetalPreviewState: @unchecked Sendable {
    private let lock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var activeGrade: PhotoGradeSettings = .default
    private var isHDREnabled: Bool = true
    private var isBypassingGrade: Bool = false
    private var isDisplayPending: Bool = false
    private weak var attachedView: MTKView?

    public init() {}

    public func attach(_ view: MTKView) {
        lock.lock()
        attachedView = view
        lock.unlock()
    }

    public func updatePixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        latestPixelBuffer = pixelBuffer
        let shouldSchedule = !isDisplayPending && attachedView != nil
        if shouldSchedule {
            isDisplayPending = true
        }
        lock.unlock()

        if shouldSchedule {
            Task { @MainActor [weak self] in
                self?.requestDisplayOnMain()
            }
        }
    }

    public func updateRenderConfig(
        grade: PhotoGradeSettings,
        isHDREnabled: Bool,
        isBypassingGrade: Bool
    ) {
        lock.lock()
        self.activeGrade = grade
        self.isHDREnabled = isHDREnabled
        self.isBypassingGrade = isBypassingGrade
        let shouldSchedule = !isDisplayPending && attachedView != nil
        if shouldSchedule {
            isDisplayPending = true
        }
        lock.unlock()

        if shouldSchedule {
            Task { @MainActor [weak self] in
                self?.requestDisplayOnMain()
            }
        }
    }

    @MainActor
    private func requestDisplayOnMain() {
        lock.lock()
        isDisplayPending = false
        let view = attachedView
        lock.unlock()
        view?.setNeedsDisplay()
    }

    public func snapshot() -> (pixelBuffer: CVPixelBuffer?, grade: PhotoGradeSettings, isHDR: Bool, isBypassed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (latestPixelBuffer, activeGrade, isHDREnabled, isBypassingGrade)
    }

    /// Captures a small downscaled UIImage from the latest live camera frame for preset thumbnails.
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
}

/// Real-time Metal/CoreImage camera viewfinder powered by `PhotoEngine` with optional EDR/HDR display.
struct VeyoCameraMetalView: UIViewRepresentable {
    let photoEngine: PhotoEngine
    let previewState: CameraMetalPreviewState
    let isHDREnabled: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(photoEngine: photoEngine, previewState: previewState)
    }

    func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: photoEngine.metalDevice)
        mtkView.delegate = context.coordinator
        mtkView.framebufferOnly = false
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.backgroundColor = .black
        mtkView.isOpaque = true
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.contentMode = .scaleAspectFill
        configureColorSpace(for: mtkView, hdr: isHDREnabled)
        context.coordinator.configuredHDR = isHDREnabled
        previewState.attach(mtkView)
        return mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        if context.coordinator.configuredHDR != isHDREnabled {
            configureColorSpace(for: uiView, hdr: isHDREnabled)
            context.coordinator.configuredHDR = isHDREnabled
            uiView.setNeedsDisplay()
        }
    }

    private func configureColorSpace(for mtkView: MTKView, hdr: Bool) {
        let targetFormat: MTLPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        if mtkView.colorPixelFormat != targetFormat {
            mtkView.colorPixelFormat = targetFormat
        }
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            if metalLayer.wantsExtendedDynamicRangeContent != hdr {
                metalLayer.wantsExtendedDynamicRangeContent = hdr
            }
            let targetCS = hdr
                ? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
                : CGColorSpace(name: CGColorSpace.displayP3)
            if let targetCS {
                metalLayer.colorspace = targetCS
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private let photoEngine: PhotoEngine
        private let previewState: CameraMetalPreviewState
        private let commandQueue: MTLCommandQueue?
        private let displayP3ColorSpace: CGColorSpace
        private let extendedLinearP3ColorSpace: CGColorSpace
        var configuredHDR: Bool?

        init(photoEngine: PhotoEngine, previewState: CameraMetalPreviewState) {
            self.photoEngine = photoEngine
            self.previewState = previewState
            self.commandQueue = photoEngine.metalDevice.makeCommandQueue()
            self.displayP3ColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            self.extendedLinearP3ColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? CGColorSpaceCreateDeviceRGB()
            super.init()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let state = previewState.snapshot()
            guard let pixelBuffer = state.pixelBuffer,
                  let commandQueue,
                  let drawable = view.currentDrawable,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                return
            }

            let drawableSize = view.drawableSize
            guard drawableSize.width > 1, drawableSize.height > 1 else { return }

            var image = CIImage(cvPixelBuffer: pixelBuffer)
            if !state.isBypassed && state.grade.isEdited {
                image = photoEngine.applyGrade(
                    state.grade,
                    to: image,
                    applyColorAdjustments: true,
                    applyCrop: false,
                    isPreview: true,
                    refineSmartBrushEdges: false
                )
            }

            // Aspect-fill into the MTKView drawable bounds
            let srcExtent = image.extent
            guard srcExtent.width > 0, srcExtent.height > 0 else { return }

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

            let outputColorSpace = state.isHDR ? extendedLinearP3ColorSpace : displayP3ColorSpace
            let destination = CIRenderDestination(
                width: Int(drawableSize.width),
                height: Int(drawableSize.height),
                pixelFormat: view.colorPixelFormat,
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
