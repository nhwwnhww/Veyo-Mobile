import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import VeyoMobileCore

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
        let needsSmartBuffer = layer.strokes.contains { $0.style == .smart && !$0.points.isEmpty }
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
            guard let strokeAlpha = rasterizeStrokeAlpha(stroke: stroke, size: workSize) else { continue }

            var effectiveStroke = strokeAlpha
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
