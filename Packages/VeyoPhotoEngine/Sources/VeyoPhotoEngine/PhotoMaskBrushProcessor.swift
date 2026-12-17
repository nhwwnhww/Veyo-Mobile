import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import VeyoMobileCore
import Vision

/// GPU-backed dual-mode brush mask compositor (Precision soft brush & Smart Auto-Mask with Guided Filter).
final class PhotoMaskBrushProcessor: @unchecked Sendable {
    private static let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let linearGrayColorSpace = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray()

    private final class MaskBox: @unchecked Sendable {
        let image: CIImage
        init(_ image: CIImage) { self.image = image }
    }

    private struct SRGBSourceBuffer {
        weak var sourceRef: CIImage?
        let width: Int
        let height: Int
        let rgba: [UInt8]
    }

    private let cache: NSCache<NSString, MaskBox> = {
        let c = NSCache<NSString, MaskBox>()
        c.countLimit = 16
        return c
    }()

    private let bufferLock = NSLock()
    private var srgbBuffers: [SRGBSourceBuffer] = []

    func removeAll() {
        cache.removeAllObjects()
        bufferLock.lock()
        srgbBuffers.removeAll()
        bufferLock.unlock()
    }

    /// Samples a 5x5 average sRGB color (`0.0...1.0`) around `normalizedPoint` (top-left origin) in unrotated source image space.
    func sampleSeedRGB(
        at normalizedPoint: MaskNormalizedPoint,
        in sourceCI: CIImage,
        ciContext: CIContext
    ) -> [Float] {
        guard let buffer = srgbSourceBuffer(
            for: sourceCI,
            targetSize: sourceCI.extent.size,
            maxLongEdge: 1024.0,
            ciContext: ciContext
        ) else {
            return [0.5, 0.5, 0.5]
        }
        return sampleSeedRGB(at: normalizedPoint, in: buffer)
    }

    private func sampleSeedRGB(
        at normalizedPoint: MaskNormalizedPoint,
        in buffer: SRGBSourceBuffer
    ) -> [Float] {
        guard buffer.width >= 2, buffer.height >= 2 else {
            return [0.5, 0.5, 0.5]
        }
        let u = min(max(normalizedPoint.x, 0.0), 1.0)
        let v = min(max(normalizedPoint.y, 0.0), 1.0)
        let cx = Int((u * Double(buffer.width - 1)).rounded())
        let cy = Int((v * Double(buffer.height - 1)).rounded())

        let x0 = max(0, cx - 2)
        let x1 = min(buffer.width - 1, cx + 2)
        let y0 = max(0, cy - 2)
        let y1 = min(buffer.height - 1, cy + 2)

        var sumR: Double = 0
        var sumG: Double = 0
        var sumB: Double = 0
        var count: Double = 0

        for y in y0...y1 {
            let rowStart = y * buffer.width
            for x in x0...x1 {
                let idx = (rowStart + x) * 4
                sumR += Double(buffer.rgba[idx])
                sumG += Double(buffer.rgba[idx + 1])
                sumB += Double(buffer.rgba[idx + 2])
                count += 1
            }
        }

        guard count > 0 else { return [0.5, 0.5, 0.5] }
        let scale = Float(1.0 / (255.0 * count))
        return [
            Float(sumR) * scale,
            Float(sumG) * scale,
            Float(sumB) * scale
        ]
    }

    private func srgbSourceBuffer(
        for sourceCI: CIImage,
        targetSize: CGSize,
        maxLongEdge: CGFloat,
        ciContext: CIContext
    ) -> SRGBSourceBuffer? {
        let normalizedSource = normalizeOrigin(sourceCI)
        guard normalizedSource.extent.width >= 2, normalizedSource.extent.height >= 2 else {
            return nil
        }

        let workSize = workingSize(for: targetSize, maxLongEdge: maxLongEdge)
        let w = max(2, Int(workSize.width.rounded()))
        let h = max(2, Int(workSize.height.rounded()))

        bufferLock.lock()
        srgbBuffers.removeAll { $0.sourceRef == nil }
        if let hit = srgbBuffers.first(where: { $0.sourceRef === sourceCI && $0.width == w && $0.height == h }) {
            bufferLock.unlock()
            return hit
        }
        bufferLock.unlock()

        let workExtent = CGRect(x: 0, y: 0, width: w, height: h)
        let fitted = fit(normalizedSource, to: workExtent)
        guard let cgImage = ciContext.createCGImage(
            fitted,
            from: workExtent,
            format: .RGBA8,
            colorSpace: Self.srgbColorSpace
        ) else {
            return nil
        }

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: Self.srgbColorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.setBlendMode(.copy)
            ctx.draw(cgImage, in: workExtent)
            return true
        }
        guard drawn else { return nil }

        let entry = SRGBSourceBuffer(sourceRef: sourceCI, width: w, height: h, rgba: rgba)
        bufferLock.lock()
        srgbBuffers.removeAll { $0.sourceRef == nil }
        if srgbBuffers.count >= 2 {
            srgbBuffers.removeFirst()
        }
        srgbBuffers.append(entry)
        bufferLock.unlock()
        return entry
    }

    /// Composites AI base mask (or black for `.brush`) with vector `strokes` in unrotated source space.
    /// Note: does NOT apply `layer.isInverted` so the caller can invert once uniformly at blend/overlay time.
    func compositeLayerMask(
        layer: PhotoMaskLayer,
        baseAIMask: CIImage?,
        sourceCI: CIImage,
        ciContext: CIContext,
        targetExtent: CGRect,
        isPreview: Bool,
        refineSmartEdges: Bool
    ) -> CIImage? {
        if layer.strokes.isEmpty {
            guard layer.kind != .brush, let baseAIMask else {
                return nil
            }
            return fit(baseAIMask, to: targetExtent)
        }

        let cacheKey = makeCacheKey(
            layerID: layer.id,
            kind: layer.kind,
            strokes: layer.strokes,
            hasBaseAI: baseAIMask != nil,
            isPreview: isPreview,
            refineSmartEdges: refineSmartEdges
        )
        if let cached = cache.object(forKey: cacheKey) {
            return fit(cached.image, to: targetExtent)
        }

        let maxLongEdge: CGFloat = isPreview ? 1024.0 : 2048.0
        let workSize = workingSize(for: targetExtent.size, maxLongEdge: maxLongEdge)
        let workExtent = CGRect(origin: .zero, size: workSize)
        let needsSmartBuffer = layer.strokes.contains { ($0.style == .smart || $0.style == .smartBox) && !$0.points.isEmpty }
        let srgbBuffer = needsSmartBuffer
            ? srgbSourceBuffer(for: sourceCI, targetSize: targetExtent.size, maxLongEdge: maxLongEdge, ciContext: ciContext)
            : nil
        lazy var fittedSource: CIImage = fit(sourceCI, to: workExtent)

        var accumulated: CIImage
        if layer.kind == .brush || baseAIMask == nil {
            accumulated = CIImage(color: .black).cropped(to: workExtent)
        } else if let baseAIMask {
            accumulated = fit(baseAIMask, to: workExtent)
        } else {
            return nil
        }

        var hasSmartStroke = false
        for stroke in layer.strokes where !stroke.points.isEmpty {
            let effectiveStroke: CIImage
            if stroke.style == .smartBox {
                hasSmartStroke = true
                guard let boxMask = buildSmartBoxMask(
                    stroke: stroke,
                    fittedSource: fittedSource,
                    srgbBuffer: srgbBuffer,
                    workExtent: workExtent,
                    ciContext: ciContext
                ) else { continue }
                effectiveStroke = boxMask
            } else {
                guard let strokeAlpha = rasterizeStrokeAlpha(stroke: stroke, size: workSize) else { continue }
                if stroke.style == .smart, let srgbBuffer {
                    hasSmartStroke = true
                    let seed: [Float]
                    if let existingSeed = stroke.seedColorRGB, existingSeed.count >= 3 {
                        seed = existingSeed
                    } else {
                        seed = sampleSeedRGB(at: stroke.points[0], in: srgbBuffer)
                    }
                    effectiveStroke = applySmartColorMask(
                        brushAlpha: strokeAlpha,
                        stroke: stroke,
                        seedRGB: (seed[0], seed[1], seed[2]),
                        srgbBuffer: srgbBuffer,
                        extent: workExtent
                    )
                } else {
                    effectiveStroke = strokeAlpha
                }
            }

            switch stroke.mode {
            case .add:
                let maxComp = CIFilter.maximumCompositing()
                maxComp.inputImage = effectiveStroke
                maxComp.backgroundImage = accumulated
                if let out = maxComp.outputImage {
                    accumulated = out.cropped(to: workExtent)
                }
            case .subtract:
                let inv = CIFilter.colorInvert()
                inv.inputImage = effectiveStroke
                if let invMask = inv.outputImage?.cropped(to: workExtent) {
                    let mul = CIFilter.multiplyCompositing()
                    mul.inputImage = invMask
                    mul.backgroundImage = accumulated
                    if let out = mul.outputImage {
                        accumulated = out.cropped(to: workExtent)
                    }
                }
            }
        }

        if hasSmartStroke && refineSmartEdges {
            if let guided = CIFilter(
                name: "CIGuidedFilter",
                parameters: [
                    "inputImage": accumulated,
                    "inputGuideImage": fittedSource,
                    "inputRadius": 4.0,
                    "inputEpsilon": 0.002
                ]
            )?.outputImage {
                let clamp = CIFilter.colorClamp()
                clamp.inputImage = guided
                clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
                clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
                if let out = clamp.outputImage {
                    accumulated = out.cropped(to: workExtent)
                }
            }
        }

        // Freeze finalized mask into bounded L8 CGImage when not actively mid-drag so subsequent slider edits stay 60fps.
        if refineSmartEdges {
            let grayCS = CGColorSpaceCreateDeviceGray()
            if let frozenCG = ciContext.createCGImage(accumulated, from: workExtent, format: .L8, colorSpace: grayCS) {
                let frozenCI = normalizeOrigin(CIImage(cgImage: frozenCG))
                cache.setObject(MaskBox(frozenCI), forKey: cacheKey)
                return fit(frozenCI, to: targetExtent)
            }
        }

        return fit(accumulated, to: targetExtent)
    }

    // MARK: - Stroke Rasterization & Smart Edge-Stopping

    private func rasterizeStrokeAlpha(stroke: PhotoMaskStroke, size: CGSize) -> CIImage? {
        let width = max(2, Int(size.width.rounded()))
        let height = max(2, Int(size.height.rounded()))
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let longEdge = CGFloat(max(width, height))
        let radiusPx = max(2.0, CGFloat(stroke.radius) * longEdge)
        // Core shrink leaves outer band for smooth feathering
        let featherFactor = CGFloat(stroke.feather)
        let coreScale = max(0.35, 1.0 - featherFactor * 0.55)
        let lineWidth = max(2.0, radiusPx * 2.0 * coreScale)

        ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(lineWidth)

        // CGContext bottom-left origin matches (1 - y) mapping from normalized top-left coordinates.
        let pts = stroke.points.map { pt in
            CGPoint(
                x: CGFloat(pt.x) * CGFloat(width),
                y: CGFloat(1.0 - pt.y) * CGFloat(height)
            )
        }
        guard let first = pts.first else { return nil }
        if pts.count == 1 {
            let dotRect = CGRect(
                x: first.x - lineWidth * 0.5,
                y: first.y - lineWidth * 0.5,
                width: lineWidth,
                height: lineWidth
            )
            ctx.fillEllipse(in: dotRect)
        } else {
            ctx.beginPath()
            ctx.move(to: first)
            for p in pts.dropFirst() {
                ctx.addLine(to: p)
            }
            ctx.strokePath()
        }

        guard let cgMask = ctx.makeImage() else { return nil }
        var ciMask = normalizeOrigin(CIImage(cgImage: cgMask))
        let blurRadius = max(0.5, radiusPx * featherFactor * 0.55)
        if blurRadius > 0.6 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = ciMask.clampedToExtent()
            blur.radius = Float(blurRadius)
            if let blurred = blur.outputImage {
                ciMask = blurred.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return ciMask
    }

    private func applySmartColorMask(
        brushAlpha: CIImage,
        stroke: PhotoMaskStroke,
        seedRGB: (Float, Float, Float),
        srgbBuffer: SRGBSourceBuffer,
        extent: CGRect
    ) -> CIImage {
        let w = srgbBuffer.width
        let h = srgbBuffer.height
        guard w >= 2, h >= 2, !stroke.points.isEmpty else { return brushAlpha }

        let longEdge = CGFloat(max(w, h))
        let radiusPx = max(2.0, CGFloat(stroke.radius) * longEdge)
        let featherFactor = CGFloat(stroke.feather)
        let pad = Int(ceil(radiusPx * (1.0 + featherFactor * 1.65) + 8.0))

        var minPtX = Double(w - 1)
        var maxPtX = 0.0
        var minPtY = Double(h - 1)
        var maxPtY = 0.0
        for pt in stroke.points {
            let px = min(max(pt.x, 0.0), 1.0) * Double(w - 1)
            let py = min(max(pt.y, 0.0), 1.0) * Double(h - 1)
            minPtX = min(minPtX, px)
            maxPtX = max(maxPtX, px)
            minPtY = min(minPtY, py)
            maxPtY = max(maxPtY, py)
        }

        let minX = max(0, Int(floor(minPtX)) - pad)
        let maxX = min(w - 1, Int(ceil(maxPtX)) + pad)
        let minY = max(0, Int(floor(minPtY)) - pad)
        let maxY = min(h - 1, Int(ceil(maxPtY)) + pad)
        guard minX <= maxX, minY <= maxY else { return brushAlpha }

        let tol = Float(min(max(stroke.tolerance, 0.0), 1.0))
        let maxDist: Float = 0.08 + tol * 0.50
        let innerDist: Float = maxDist * 0.35
        let denom = max(0.0001, maxDist - innerDist)

        let seedR = seedRGB.0
        let seedG = seedRGB.1
        let seedB = seedRGB.2

        var simBytes = [UInt8](repeating: 0, count: w * h)
        srgbBuffer.rgba.withUnsafeBufferPointer { srcPtr in
            guard let src = srcPtr.baseAddress else { return }
            simBytes.withUnsafeMutableBufferPointer { dstPtr in
                guard let dst = dstPtr.baseAddress else { return }
                for y in minY...maxY {
                    let rowOffset = y * w
                    for x in minX...maxX {
                        let pxOffset = (rowOffset + x) * 4
                        let r = Float(src[pxOffset]) * (1.0 / 255.0)
                        let g = Float(src[pxOffset + 1]) * (1.0 / 255.0)
                        let b = Float(src[pxOffset + 2]) * (1.0 / 255.0)
                        let dr = r - seedR
                        let dg = g - seedG
                        let db = b - seedB
                        let dist = sqrt((dr * dr + dg * dg + db * db) * (1.0 / 3.0))

                        let sim: Float
                        if dist <= innerDist {
                            sim = 1.0
                        } else if dist >= maxDist {
                            sim = 0.0
                        } else {
                            let t = (maxDist - dist) / denom
                            sim = t * t * (3.0 - 2.0 * t)
                        }
                        dst[rowOffset + x] = UInt8(min(max(sim * 255.0 + 0.5, 0.0), 255.0))
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(simBytes) as CFData),
              let simCG = CGImage(
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: w,
                  space: Self.linearGrayColorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return brushAlpha
        }

        let simMask = fit(CIImage(cgImage: simCG), to: extent)
        let mul = CIFilter.multiplyCompositing()
        mul.inputImage = simMask
        mul.backgroundImage = brushAlpha
        return mul.outputImage?.cropped(to: extent) ?? brushAlpha
    }

    // MARK: - Smart Box Contour Extraction & Fringe Trimming

    private func buildSmartBoxMask(
        stroke: PhotoMaskStroke,
        fittedSource: CIImage,
        srgbBuffer: SRGBSourceBuffer?,
        workExtent: CGRect,
        ciContext: CIContext
    ) -> CIImage? {
        guard stroke.points.count >= 2 else { return nil }
        let p0 = stroke.points[0]
        let p1 = stroke.points[1]
        let minX = min(p0.x, p1.x)
        let maxX = max(p0.x, p1.x)
        let minY = min(p0.y, p1.y)
        let maxY = max(p0.y, p1.y)
        guard (maxX - minX) >= 0.008, (maxY - minY) >= 0.008 else { return nil }

        let w = workExtent.width
        let h = workExtent.height
        let boxRect = CGRect(
            x: floor(CGFloat(minX) * w),
            y: floor(CGFloat(1.0 - maxY) * h),
            width: max(4, ceil(CGFloat(maxX - minX) * w)),
            height: max(4, ceil(CGFloat(maxY - minY) * h))
        ).intersection(workExtent).integral
        guard boxRect.width >= 4, boxRect.height >= 4 else { return nil }

        let blackCanvas = CIImage(color: .black).cropped(to: workExtent)
        let whiteBox = CIImage(color: .white)
            .cropped(to: boxRect)
            .composited(over: blackCanvas)
            .cropped(to: workExtent)

        // Expand ROI around box so Vision sees surrounding background context.
        let padX = max(24.0, boxRect.width * 0.18)
        let padY = max(24.0, boxRect.height * 0.18)
        let paddedRect = boxRect.insetBy(dx: -padX, dy: -padY).intersection(workExtent).integral

        var foregroundInBox: CIImage?
        if paddedRect.width >= 8, paddedRect.height >= 8,
           let roiCG = ciContext.createCGImage(
               fittedSource.cropped(to: paddedRect),
               from: paddedRect,
               format: .RGBA8,
               colorSpace: Self.srgbColorSpace
           ) {
            let handler = VNImageRequestHandler(cgImage: roiCG, orientation: .up, options: [:])
            let request = VNGenerateForegroundInstanceMaskRequest()
            if (try? handler.perform([request])) != nil,
               let result = request.results?.first,
               !result.allInstances.isEmpty,
               let maskBuffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler) {
                let rawMask = fit(
                    CIImage(cvPixelBuffer: maskBuffer),
                    to: CGRect(origin: .zero, size: paddedRect.size)
                ).transformed(by: CGAffineTransform(translationX: paddedRect.minX, y: paddedRect.minY))
                let croppedMask = rawMask.cropped(to: boxRect)
                foregroundInBox = thresholdContourMask(croppedMask, tolerance: stroke.tolerance, rect: boxRect)
            }
        }

        if let fgMask = foregroundInBox {
            let coverage = averageMaskValue(in: boxRect, image: fgMask, ciContext: ciContext)
            switch stroke.mode {
            case .add:
                if coverage > 0.02 {
                    return fgMask.composited(over: blackCanvas).cropped(to: workExtent)
                }
            case .subtract:
                // When a foreground object contour passes through the box, protect the object interior
                // and erase only the stray spillover outside the contour.
                if coverage > 0.03 && coverage < 0.96 {
                    let inv = CIFilter.colorInvert()
                    inv.inputImage = fgMask
                    if let outsideContour = inv.outputImage?.cropped(to: boxRect) {
                        return outsideContour.composited(over: blackCanvas).cropped(to: workExtent)
                    }
                }
                return whiteBox
            }
        }

        // Fallback when Vision finds no foreground instance inside the box:
        // for .add, separate interior subject from box-border background by color contrast;
        // for .subtract, cleanly erase the drawn box.
        if stroke.mode == .add, let srgbBuffer,
           let contrastMask = buildBorderContrastBoxMask(
               minX: minX, maxX: maxX, minY: minY, maxY: maxY,
               tolerance: stroke.tolerance,
               srgbBuffer: srgbBuffer,
               extent: workExtent
           ) {
            let coverage = averageMaskValue(in: boxRect, image: contrastMask, ciContext: ciContext)
            if coverage > 0.03 {
                return contrastMask
            }
        }

        return whiteBox
    }

    private func thresholdContourMask(_ mask: CIImage, tolerance: Double, rect: CGRect) -> CIImage {
        let tol = min(max(tolerance, 0.05), 1.0)
        // Higher tolerance lowers the threshold so more of the soft contour is retained.
        let threshold = 0.68 - tol * 0.48
        let slope: CGFloat = 5.0
        let bias = CGFloat(0.5 - threshold * Double(slope))

        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = mask
        matrix.rVector = CIVector(x: slope, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: slope, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: slope, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

        guard let adjusted = matrix.outputImage else { return mask.cropped(to: rect) }
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = adjusted
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return clamp.outputImage?.cropped(to: rect) ?? mask.cropped(to: rect)
    }

    private func buildBorderContrastBoxMask(
        minX: Double,
        maxX: Double,
        minY: Double,
        maxY: Double,
        tolerance: Double,
        srgbBuffer: SRGBSourceBuffer,
        extent: CGRect
    ) -> CIImage? {
        let w = srgbBuffer.width
        let h = srgbBuffer.height
        guard w >= 4, h >= 4 else { return nil }

        let x0 = max(0, min(w - 1, Int(floor(minX * Double(w - 1)))))
        let x1 = max(x0, min(w - 1, Int(ceil(maxX * Double(w - 1)))))
        let y0 = max(0, min(h - 1, Int(floor(minY * Double(h - 1)))))
        let y1 = max(y0, min(h - 1, Int(ceil(maxY * Double(h - 1)))))
        guard (x1 - x0) >= 4, (y1 - y0) >= 4 else { return nil }

        // Sample the 2px perimeter ring of the box as local background color.
        var bgR: Double = 0
        var bgG: Double = 0
        var bgB: Double = 0
        var bgCount: Double = 0

        srgbBuffer.rgba.withUnsafeBufferPointer { srcPtr in
            guard let src = srcPtr.baseAddress else { return }
            for y in y0...y1 {
                let isHorizEdge = (y <= y0 + 1) || (y >= y1 - 1)
                let rowOffset = y * w
                if isHorizEdge {
                    for x in x0...x1 {
                        let idx = (rowOffset + x) * 4
                        bgR += Double(src[idx])
                        bgG += Double(src[idx + 1])
                        bgB += Double(src[idx + 2])
                        bgCount += 1
                    }
                } else {
                    for x in [x0, min(x0 + 1, x1), max(x1 - 1, x0), x1] {
                        let idx = (rowOffset + x) * 4
                        bgR += Double(src[idx])
                        bgG += Double(src[idx + 1])
                        bgB += Double(src[idx + 2])
                        bgCount += 1
                    }
                }
            }
        }
        guard bgCount > 0 else { return nil }
        let meanR = Float(bgR / (255.0 * bgCount))
        let meanG = Float(bgG / (255.0 * bgCount))
        let meanB = Float(bgB / (255.0 * bgCount))

        // Higher tolerance allows pixels closer to the border color to still be included.
        let tol = Float(min(max(tolerance, 0.05), 1.0))
        let lowDist: Float = max(0.03, 0.16 - tol * 0.11)
        let highDist: Float = lowDist + 0.14
        let denom = max(0.0001, highDist - lowDist)

        var maskBytes = [UInt8](repeating: 0, count: w * h)
        srgbBuffer.rgba.withUnsafeBufferPointer { srcPtr in
            guard let src = srcPtr.baseAddress else { return }
            maskBytes.withUnsafeMutableBufferPointer { dstPtr in
                guard let dst = dstPtr.baseAddress else { return }
                for y in y0...y1 {
                    let rowOffset = y * w
                    for x in x0...x1 {
                        let idx = (rowOffset + x) * 4
                        let dr = Float(src[idx]) * (1.0 / 255.0) - meanR
                        let dg = Float(src[idx + 1]) * (1.0 / 255.0) - meanG
                        let db = Float(src[idx + 2]) * (1.0 / 255.0) - meanB
                        let dist = sqrt((dr * dr + dg * dg + db * db) * (1.0 / 3.0))
                        let fg: Float
                        if dist <= lowDist {
                            fg = 0.0
                        } else if dist >= highDist {
                            fg = 1.0
                        } else {
                            let t = (dist - lowDist) / denom
                            fg = t * t * (3.0 - 2.0 * t)
                        }
                        dst[rowOffset + x] = UInt8(min(max(fg * 255.0 + 0.5, 0.0), 255.0))
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(maskBytes) as CFData),
              let cg = CGImage(
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: w,
                  space: Self.linearGrayColorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return fit(CIImage(cgImage: cg), to: extent)
    }

    private func averageMaskValue(in rect: CGRect, image: CIImage, ciContext: CIContext) -> Float {
        guard rect.width >= 1, rect.height >= 1 else { return 0 }
        let avgFilter = CIFilter.areaAverage()
        avgFilter.inputImage = image.cropped(to: rect)
        avgFilter.extent = rect
        guard let avgOutput = avgFilter.outputImage else { return 0 }
        var pixel = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            avgOutput,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: Self.srgbColorSpace
        )
        return Float(pixel[0]) / 255.0
    }

    // MARK: - Helpers

    private func workingSize(for size: CGSize, maxLongEdge: CGFloat) -> CGSize {
        let w = max(size.width, 2)
        let h = max(size.height, 2)
        let longEdge = max(w, h)
        guard longEdge > maxLongEdge else {
            return CGSize(width: w.rounded(), height: h.rounded())
        }
        let scale = maxLongEdge / longEdge
        return CGSize(width: max(2, (w * scale).rounded()), height: max(2, (h * scale).rounded()))
    }

    private func fit(_ image: CIImage, to targetExtent: CGRect) -> CIImage {
        let normalized = normalizeOrigin(image)
        let w = normalized.extent.width
        let h = normalized.extent.height
        guard w > 0, h > 0 else { return normalized.cropped(to: targetExtent) }
        if abs(w - targetExtent.width) < 0.5 && abs(h - targetExtent.height) < 0.5 {
            return normalized.cropped(to: targetExtent)
        }
        let sx = targetExtent.width / w
        let sy = targetExtent.height / h
        return normalized
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: targetExtent)
    }

    private func normalizeOrigin(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isNull, !extent.isInfinite else { return image }
        if abs(extent.origin.x) < 0.001 && abs(extent.origin.y) < 0.001 {
            return image
        }
        return image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
    }

    private func makeCacheKey(
        layerID: UUID,
        kind: PhotoMaskKind,
        strokes: [PhotoMaskStroke],
        hasBaseAI: Bool,
        isPreview: Bool,
        refineSmartEdges: Bool
    ) -> NSString {
        var hasher = Hasher()
        hasher.combine(layerID)
        hasher.combine(kind)
        hasher.combine(strokes)
        hasher.combine(hasBaseAI)
        hasher.combine(isPreview)
        hasher.combine(refineSmartEdges)
        return "brush_\(hasher.finalize())" as NSString
    }
}
