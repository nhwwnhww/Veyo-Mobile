import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal
import VeyoMobileCore

/// GPU-accelerated CoreImage (Metal-backed) compositor for Workspace timeline transitions.
/// Renders all built-in transition presets (Basic, Camera, Mask, FX) at interactive 60fps
/// for both live preview scrubbing/playback and one-shot transition dock previews.
public final class WorkspaceTransitionCompositor: @unchecked Sendable {
    public static let shared = WorkspaceTransitionCompositor()

    private let ciContext: CIContext

    private init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [
                .workingColorSpace: CGColorSpaceCreateDeviceRGB(),
                .cacheIntermediates: false
            ])
        } else {
            self.ciContext = CIContext(options: [
                .useSoftwareRenderer: false,
                .cacheIntermediates: false
            ])
        }
    }

    /// Renders a single composited transition frame between `fromImage` (outgoing clip)
    /// and `toImage` (incoming clip) at `rawProgress` in `[0, 1]`.
    public func render(
        from fromImage: CGImage,
        to toImage: CGImage,
        transition: WorkspaceTransitionConfig,
        rawProgress: Double,
        outputSize: CGSize? = nil
    ) -> CGImage? {
        let clampedRaw = min(max(rawProgress.isFinite ? rawProgress : 0, 0), 1)
        let t = transition.easing.evaluate(clampedRaw)

        let targetSize: CGSize
        if let outputSize, outputSize.width > 1, outputSize.height > 1 {
            targetSize = outputSize
        } else {
            // Keep preview crisp and fast (max 1280px long edge)
            let w = CGFloat(fromImage.width)
            let h = CGFloat(fromImage.height)
            let maxEdge = max(w, h, 1)
            let scale = min(1.0, 1280.0 / maxEdge)
            targetSize = CGSize(
                width: max(2, (w * scale).rounded()),
                height: max(2, (h * scale).rounded())
            )
        }
        let extent = CGRect(origin: .zero, size: targetSize)

        let imgA = aspectFill(CIImage(cgImage: fromImage), into: extent)
        let imgB = aspectFill(CIImage(cgImage: toImage), into: extent)

        let composited: CIImage
        switch transition.effectID {
        // MARK: - Basic
        case "cross_dissolve":
            composited = blendCrossDissolve(a: imgA, b: imgB, t: t)
        case "blur_dissolve":
            let intensity = transition.parameters["intensity"] ?? 0.65
            composited = renderBlurDissolve(a: imgA, b: imgB, t: t, intensity: intensity, extent: extent)
        case "dip_to_black":
            let hold = transition.parameters["holdBlack"] ?? 0.15
            composited = renderDipToColor(a: imgA, b: imgB, t: t, hold: hold, color: .black, extent: extent)
        case "dip_to_white":
            let hold = transition.parameters["holdWhite"] ?? 0.12
            composited = renderDipToColor(a: imgA, b: imgB, t: t, hold: hold, color: .white, extent: extent)
        case "light_bloom":
            let bloom = transition.parameters["bloom"] ?? 0.70
            composited = renderLightBloom(a: imgA, b: imgB, t: t, strength: bloom, extent: extent)
        case "slide_left":
            composited = renderSlide(a: imgA, b: imgB, t: t, directionX: -1, directionY: 0, extent: extent)
        case "slide_right":
            composited = renderSlide(a: imgA, b: imgB, t: t, directionX: 1, directionY: 0, extent: extent)

        // MARK: - Camera
        case "blur_left":
            let intensity = transition.parameters["intensity"] ?? 0.70
            composited = renderDirectionalBlurPush(a: imgA, b: imgB, t: t, dirX: -1, dirY: 0, blurAngle: 0, intensity: intensity, extent: extent)
        case "blur_up":
            let intensity = transition.parameters["intensity"] ?? 0.70
            composited = renderDirectionalBlurPush(a: imgA, b: imgB, t: t, dirX: 0, dirY: 1, blurAngle: .pi / 2, intensity: intensity, extent: extent)
        case "stretch_left":
            let stretch = transition.parameters["stretch"] ?? 1.0
            let blur = transition.parameters["motionBlur"] ?? 0.65
            composited = renderStretchWhip(a: imgA, b: imgB, t: t, dirX: -1, stretch: stretch, blur: blur, extent: extent)
        case "stretch_right":
            let stretch = transition.parameters["stretch"] ?? 1.0
            let blur = transition.parameters["motionBlur"] ?? 0.65
            composited = renderStretchWhip(a: imgA, b: imgB, t: t, dirX: 1, stretch: stretch, blur: blur, extent: extent)
        case "zoom_out":
            let scale = transition.parameters["scale"] ?? 1.65
            let radialBlur = transition.parameters["radialBlur"] ?? 0.55
            composited = renderZoomOut(a: imgA, b: imgB, t: t, maxScale: scale, radialBlur: radialBlur, extent: extent)
        case "spin_cw":
            let deg = transition.parameters["rotationDegrees"] ?? 90.0
            let zoomFill = transition.parameters["zoomFill"] ?? 1.25
            composited = renderSpinCW(a: imgA, b: imgB, t: t, degrees: deg, zoomFill: zoomFill, extent: extent)

        // MARK: - Mask
        case "wipe_left":
            composited = renderLinearWipe(a: imgA, b: imgB, t: t, leftToRight: false, extent: extent)
        case "wipe_right":
            composited = renderLinearWipe(a: imgA, b: imgB, t: t, leftToRight: true, extent: extent)
        case "iris_circle":
            composited = renderIrisCircle(a: imgA, b: imgB, t: t, extent: extent)
        case "barn_door":
            composited = renderBarnDoor(a: imgA, b: imgB, t: t, extent: extent)

        // MARK: - FX
        case "rgb_glitch":
            composited = renderRGBGlitch(a: imgA, b: imgB, t: t, extent: extent)
        case "whip_pan":
            composited = renderWhipPan(a: imgA, b: imgB, t: t, extent: extent)
        case "zoom_blur":
            composited = renderZoomBlur(a: imgA, b: imgB, t: t, extent: extent)

        default:
            composited = blendCrossDissolve(a: imgA, b: imgB, t: t)
        }

        return ciContext.createCGImage(composited.cropped(to: extent), from: extent)
    }

    // MARK: - Helpers

    private func aspectFill(_ image: CIImage, into target: CGRect) -> CIImage {
        let src = image.extent
        guard src.width > 0, src.height > 0 else {
            return CIImage(color: .black).cropped(to: target)
        }
        let scale = max(target.width / src.width, target.height / src.height)
        let scaledW = src.width * scale
        let scaledH = src.height * scale
        let dx = target.midX - scaledW * 0.5 - src.minX * scale
        let dy = target.midY - scaledH * 0.5 - src.minY * scale
        let transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale)
        return image.transformed(by: transform).cropped(to: target)
    }

    private func blendCrossDissolve(a: CIImage, b: CIImage, t: Double) -> CIImage {
        let filter = CIFilter.dissolveTransition()
        filter.inputImage = a
        filter.targetImage = b
        filter.time = Float(t)
        return filter.outputImage ?? b
    }

    private func setOpacity(_ image: CIImage, alpha: Double) -> CIImage {
        let a = CGFloat(min(max(alpha, 0), 1))
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: a)
        return filter.outputImage ?? image
    }

    private func renderBlurDissolve(a: CIImage, b: CIImage, t: Double, intensity: Double, extent: CGRect) -> CIImage {
        let peak = sin(t * .pi)
        let radius = Float(peak * 36.0 * max(0.2, intensity))
        let mixed = blendCrossDissolve(a: a, b: b, t: t)
        guard radius > 0.25 else { return mixed }
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = mixed.clampedToExtent()
        blur.radius = radius
        return (blur.outputImage ?? mixed).cropped(to: extent)
    }

    private func renderDipToColor(a: CIImage, b: CIImage, t: Double, hold: Double, color: CIColor, extent: CGRect) -> CIImage {
        let clampedHold = min(max(hold, 0.0), 0.45)
        let halfHold = clampedHold * 0.5
        let bg = CIImage(color: color).cropped(to: extent)

        if t < 0.5 - halfHold {
            let phase = t / max(0.01, 0.5 - halfHold)
            return setOpacity(a, alpha: 1.0 - phase).composited(over: bg)
        } else if t > 0.5 + halfHold {
            let phase = (t - (0.5 + halfHold)) / max(0.01, 0.5 - halfHold)
            return setOpacity(b, alpha: phase).composited(over: bg)
        } else {
            return bg
        }
    }

    private func renderLightBloom(a: CIImage, b: CIImage, t: Double, strength: Double, extent: CGRect) -> CIImage {
        let peak = sin(t * .pi)
        let mixed = blendCrossDissolve(a: a, b: b, t: t)

        let exposure = CIFilter.exposureAdjust()
        exposure.inputImage = mixed
        exposure.ev = Float(peak * 2.4 * max(0.3, strength))
        let brightened = exposure.outputImage ?? mixed

        let bloom = CIFilter.bloom()
        bloom.inputImage = brightened.clampedToExtent()
        bloom.radius = Float(18.0 + peak * 28.0)
        bloom.intensity = Float(peak * 1.15 * max(0.3, strength))
        return (bloom.outputImage ?? brightened).cropped(to: extent)
    }

    private func renderSlide(a: CIImage, b: CIImage, t: Double, directionX: CGFloat, directionY: CGFloat, extent: CGRect) -> CIImage {
        let w = extent.width
        let h = extent.height
        let shiftedA = a.transformed(by: CGAffineTransform(translationX: directionX * w * CGFloat(t), y: directionY * h * CGFloat(t)))
        let shiftedB = b.transformed(by: CGAffineTransform(translationX: -directionX * w * CGFloat(1.0 - t), y: -directionY * h * CGFloat(1.0 - t)))
        return shiftedB.composited(over: shiftedA).cropped(to: extent)
    }

    private func renderDirectionalBlurPush(
        a: CIImage,
        b: CIImage,
        t: Double,
        dirX: CGFloat,
        dirY: CGFloat,
        blurAngle: Float,
        intensity: Double,
        extent: CGRect
    ) -> CIImage {
        let slide = renderSlide(a: a, b: b, t: t, directionX: dirX, directionY: dirY, extent: extent)
        let peak = sin(t * .pi)
        let radius = Float(peak * 44.0 * max(0.2, intensity))
        guard radius > 0.3 else { return slide }
        let blur = CIFilter.motionBlur()
        blur.inputImage = slide.clampedToExtent()
        blur.radius = radius
        blur.angle = blurAngle
        return (blur.outputImage ?? slide).cropped(to: extent)
    }

    private func renderStretchWhip(
        a: CIImage,
        b: CIImage,
        t: Double,
        dirX: CGFloat,
        stretch: Double,
        blur: Double,
        extent: CGRect
    ) -> CIImage {
        let peak = sin(t * .pi)
        let scaleX = 1.0 + CGFloat(peak * 0.95 * max(0.2, stretch))
        let active = t < 0.5 ? a : b
        let phase = t < 0.5 ? t * 2.0 : (1.0 - t) * 2.0
        let cx = extent.midX
        let cy = extent.midY
        let shiftX = dirX * extent.width * CGFloat(t < 0.5 ? phase * 0.32 : -(phase * 0.32))

        let xf = CGAffineTransform(translationX: cx + shiftX, y: cy)
            .scaledBy(x: scaleX, y: 1.0)
            .translatedBy(x: -cx, y: -cy)
        let stretched = active.clampedToExtent().transformed(by: xf).cropped(to: extent)

        let motion = CIFilter.motionBlur()
        motion.inputImage = stretched.clampedToExtent()
        motion.radius = Float(peak * 52.0 * max(0.2, blur))
        motion.angle = 0
        return (motion.outputImage ?? stretched).cropped(to: extent)
    }

    private func renderZoomOut(a: CIImage, b: CIImage, t: Double, maxScale: Double, radialBlur: Double, extent: CGRect) -> CIImage {
        let cx = extent.midX
        let cy = extent.midY
        let peak = sin(t * .pi)

        let scaleA = CGFloat(1.0 - 0.35 * t)
        let xfA = CGAffineTransform(translationX: cx, y: cy)
            .scaledBy(x: scaleA, y: scaleA)
            .translatedBy(x: -cx, y: -cy)
        let scaledA = a.clampedToExtent().transformed(by: xfA).cropped(to: extent)

        let startScaleB = max(1.15, maxScale)
        let scaleB = CGFloat(startScaleB - (startScaleB - 1.0) * t)
        let xfB = CGAffineTransform(translationX: cx, y: cy)
            .scaledBy(x: scaleB, y: scaleB)
            .translatedBy(x: -cx, y: -cy)
        let scaledB = b.clampedToExtent().transformed(by: xfB).cropped(to: extent)

        let mixed = blendCrossDissolve(a: scaledA, b: scaledB, t: t)
        let zoomFilter = CIFilter.zoomBlur()
        zoomFilter.inputImage = mixed.clampedToExtent()
        zoomFilter.center = CGPoint(x: cx, y: cy)
        zoomFilter.amount = Float(peak * 22.0 * max(0.2, radialBlur))
        return (zoomFilter.outputImage ?? mixed).cropped(to: extent)
    }

    private func renderSpinCW(a: CIImage, b: CIImage, t: Double, degrees: Double, zoomFill: Double, extent: CGRect) -> CIImage {
        let cx = extent.midX
        let cy = extent.midY
        let peak = sin(t * .pi)
        let totalRad = CGFloat(degrees * .pi / 180.0)
        let scale = CGFloat(1.0 + (max(1.05, zoomFill) - 1.0) * peak)

        let active = t < 0.5 ? a : b
        let angle = t < 0.5
            ? -totalRad * CGFloat(t)
            : totalRad * CGFloat(1.0 - t)

        let xf = CGAffineTransform(translationX: cx, y: cy)
            .rotated(by: angle)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -cx, y: -cy)
        let rotated = active.clampedToExtent().transformed(by: xf).cropped(to: extent)

        let blur = CIFilter.zoomBlur()
        blur.inputImage = rotated.clampedToExtent()
        blur.center = CGPoint(x: cx, y: cy)
        blur.amount = Float(peak * 14.0)
        return (blur.outputImage ?? rotated).cropped(to: extent)
    }

    private func renderLinearWipe(a: CIImage, b: CIImage, t: Double, leftToRight: Bool, extent: CGRect) -> CIImage {
        let w = extent.width
        let revealRect: CGRect
        if leftToRight {
            revealRect = CGRect(x: 0, y: 0, width: w * CGFloat(t), height: extent.height)
        } else {
            let cutX = w * CGFloat(1.0 - t)
            revealRect = CGRect(x: cutX, y: 0, width: w - cutX, height: extent.height)
        }
        let croppedB = b.cropped(to: revealRect)
        return croppedB.composited(over: a).cropped(to: extent)
    }

    private func renderIrisCircle(a: CIImage, b: CIImage, t: Double, extent: CGRect) -> CIImage {
        let maxR = hypot(extent.width, extent.height) * 0.55
        let currentR = max(1.0, maxR * CGFloat(t))
        let feather = max(6.0, maxR * 0.04)

        let maskGen = CIFilter.radialGradient()
        maskGen.center = CGPoint(x: extent.midX, y: extent.midY)
        maskGen.radius0 = Float(max(0, currentR - feather))
        maskGen.radius1 = Float(currentR)
        maskGen.color0 = CIColor.white
        maskGen.color1 = CIColor.black

        guard let mask = maskGen.outputImage?.cropped(to: extent) else {
            return blendCrossDissolve(a: a, b: b, t: t)
        }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = b
        blend.backgroundImage = a
        blend.maskImage = mask
        return (blend.outputImage ?? b).cropped(to: extent)
    }

    private func renderBarnDoor(a: CIImage, b: CIImage, t: Double, extent: CGRect) -> CIImage {
        let halfOpen = extent.width * 0.5 * CGFloat(t)
        let revealRect = CGRect(
            x: extent.midX - halfOpen,
            y: 0,
            width: halfOpen * 2.0,
            height: extent.height
        )
        return b.cropped(to: revealRect).composited(over: a).cropped(to: extent)
    }

    private func renderRGBGlitch(a: CIImage, b: CIImage, t: Double, extent: CGRect) -> CIImage {
        let peak = sin(t * .pi)
        let base = t < 0.5 ? a : b
        let shift = CGFloat(peak * 28.0)

        let redOnly = CIFilter.colorMatrix()
        redOnly.inputImage = base.transformed(by: CGAffineTransform(translationX: -shift, y: 0))
        redOnly.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        redOnly.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)

        let greenOnly = CIFilter.colorMatrix()
        greenOnly.inputImage = base
        greenOnly.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        greenOnly.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)

        let blueOnly = CIFilter.colorMatrix()
        blueOnly.inputImage = base.transformed(by: CGAffineTransform(translationX: shift, y: 0))
        blueOnly.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        blueOnly.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)

        guard let rImg = redOnly.outputImage,
              let gImg = greenOnly.outputImage,
              let bImg = blueOnly.outputImage else {
            return blendCrossDissolve(a: a, b: b, t: t)
        }
        let add1 = CIFilter.additionCompositing()
        add1.inputImage = rImg
        add1.backgroundImage = gImg
        let add2 = CIFilter.additionCompositing()
        add2.inputImage = bImg
        add2.backgroundImage = add1.outputImage ?? gImg
        return (add2.outputImage ?? base).cropped(to: extent)
    }

    private func renderWhipPan(a: CIImage, b: CIImage, t: Double, extent: CGRect) -> CIImage {
        let pushed = renderDirectionalBlurPush(a: a, b: b, t: t, dirX: -1, dirY: 0, blurAngle: 0, intensity: 1.0, extent: extent)
        let peak = sin(t * .pi)
        let exp = CIFilter.exposureAdjust()
        exp.inputImage = pushed
        exp.ev = Float(peak * 1.1)
        return (exp.outputImage ?? pushed).cropped(to: extent)
    }

    private func renderZoomBlur(a: CIImage, b: CIImage, t: Double, extent: CGRect) -> CIImage {
        let cx = extent.midX
        let cy = extent.midY
        let peak = sin(t * .pi)
        let active = t < 0.5 ? a : b
        let scale: CGFloat = t < 0.5
            ? CGFloat(1.0 + t * 1.6)
            : CGFloat(1.0 + (1.0 - t) * 1.1)
        let xf = CGAffineTransform(translationX: cx, y: cy)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -cx, y: -cy)
        let zoomed = active.clampedToExtent().transformed(by: xf).cropped(to: extent)

        let blur = CIFilter.zoomBlur()
        blur.inputImage = zoomed.clampedToExtent()
        blur.center = CGPoint(x: cx, y: cy)
        blur.amount = Float(peak * 32.0)
        return (blur.outputImage ?? zoomed).cropped(to: extent)
    }
}
