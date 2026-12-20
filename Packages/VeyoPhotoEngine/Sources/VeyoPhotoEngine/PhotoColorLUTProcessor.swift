import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import VeyoMobileCore

/// Shared Fritsch-Carlson Monotone Cubic Hermite Spline used by both the GPU 1D/3D LUT generator
/// and the SwiftUI interactive Tone Curve canvas.
public enum MonotoneCubicSpline {
    public static func evaluate(x rawX: Double, points rawPoints: [ToneCurvePoint]) -> Double {
        let x = min(max(rawX, 0.0), 1.0)
        let pts = normalizedPoints(rawPoints)
        guard pts.count >= 2 else { return x }

        if x <= pts[0].x { return pts[0].y }
        if x >= pts[pts.count - 1].x { return pts[pts.count - 1].y }

        let n = pts.count
        var h = [Double](repeating: 0, count: n - 1)
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(pts[i + 1].x - pts[i].x, 1e-6)
            d[i] = (pts[i + 1].y - pts[i].y) / h[i]
        }

        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        for i in 1..<(n - 1) {
            if d[i - 1] * d[i] <= 0 {
                m[i] = 0
            } else {
                m[i] = 0.5 * (d[i - 1] + d[i])
            }
        }

        for i in 0..<(n - 1) {
            if abs(d[i]) < 1e-8 {
                m[i] = 0
                m[i + 1] = 0
            } else {
                let a = m[i] / d[i]
                let b = m[i + 1] / d[i]
                let magSq = a * a + b * b
                if magSq > 9.0 {
                    let tau = 3.0 / sqrt(magSq)
                    m[i] = tau * a * d[i]
                    m[i + 1] = tau * b * d[i]
                }
            }
        }

        var seg = 0
        for i in 0..<(n - 1) {
            if x >= pts[i].x && x <= pts[i + 1].x {
                seg = i
                break
            }
        }

        let t = (x - pts[seg].x) / h[seg]
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
        let h10 = t3 - 2.0 * t2 + t
        let h01 = -2.0 * t3 + 3.0 * t2
        let h11 = t3 - t2

        let y = h00 * pts[seg].y + h10 * h[seg] * m[seg] + h01 * pts[seg + 1].y + h11 * h[seg] * m[seg + 1]
        return min(max(y, 0.0), 1.0)
    }

    public static func buildTable(points: [ToneCurvePoint], size: Int = 256) -> [Float] {
        guard size >= 2 else { return [0, 1] }
        let denom = Double(size - 1)
        var table = [Float](repeating: 0, count: size)
        for i in 0..<size {
            table[i] = Float(evaluate(x: Double(i) / denom, points: points))
        }
        return table
    }

    private static func normalizedPoints(_ raw: [ToneCurvePoint]) -> [ToneCurvePoint] {
        let sorted = raw.sorted { $0.x < $1.x }
        guard sorted.count >= 2 else {
            return [ToneCurvePoint(x: 0, y: 0), ToneCurvePoint(x: 1, y: 1)]
        }
        var out: [ToneCurvePoint] = []
        out.reserveCapacity(sorted.count)
        for pt in sorted {
            if let prev = out.last, abs(pt.x - prev.x) < 1e-4 {
                out[out.count - 1] = ToneCurvePoint(id: pt.id, x: prev.x, y: pt.y)
            } else {
                out.append(pt)
            }
        }
        if out.count < 2 {
            return [ToneCurvePoint(x: 0, y: 0), ToneCurvePoint(x: 1, y: 1)]
        }
        return out
    }
}

/// Multi-channel RGB + Luminance histogram for live Photo Develop overlay.
public struct PhotoRGBHistogram: Sendable, Equatable {
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]
    public let luma: [Float]
    public let hasShadowClipping: Bool
    public let hasHighlightClipping: Bool

    public static let empty = PhotoRGBHistogram(
        red: [],
        green: [],
        blue: [],
        luma: [],
        hasShadowClipping: false,
        hasHighlightClipping: false
    )

    public var isEmpty: Bool {
        red.isEmpty || green.isEmpty || blue.isEmpty || luma.isEmpty
    }

    public init(
        red: [Float],
        green: [Float],
        blue: [Float],
        luma: [Float],
        hasShadowClipping: Bool,
        hasHighlightClipping: Bool
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.luma = luma
        self.hasShadowClipping = hasShadowClipping
        self.hasHighlightClipping = hasHighlightClipping
    }
}

/// GPU Display P3 Color Cube processor for Tone Curve, 8-color HSL Mixer, Point Color & Visualize Range.
/// Uses a fast 17³ cube during interactive 60fps preview and 33³ for full-resolution export.
final class PhotoColorLUTProcessor: @unchecked Sendable {
    private let cache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.countLimit = 8
        return c
    }()

    func apply(
        to image: CIImage,
        toneCurve: ToneCurveSettings,
        colorMixer: PhotoColorMixerSettings,
        pointColor: PhotoPointColorSettings,
        visualizeRangeSwatchID: UUID?,
        displayP3ColorSpace: CGColorSpace,
        isPreview: Bool = false
    ) -> CIImage {
        let curveActive = toneCurve.isEnabled && !toneCurve.isDefault
        let mixerActive = colorMixer.isEnabled && !colorMixer.isDefault
        let pointActive = pointColor.isEnabled && !pointColor.isDefault
        let activeVisualizeSwatch = pointColor.swatches.first { $0.id == visualizeRangeSwatchID }

        guard curveActive || mixerActive || pointActive || activeVisualizeSwatch != nil else {
            return image
        }

        let dimension = isPreview ? 17 : 33
        let cacheKey = makeCacheKey(
            dimension: dimension,
            toneCurve: curveActive ? toneCurve : .default,
            colorMixer: mixerActive ? colorMixer : .default,
            pointColor: (pointActive || activeVisualizeSwatch != nil) ? pointColor : .default,
            visualizeID: activeVisualizeSwatch?.id
        )

        let cubeData: Data
        if let cached = cache.object(forKey: cacheKey) {
            cubeData = cached as Data
        } else {
            cubeData = buildCubeData(
                dimension: dimension,
                toneCurve: curveActive ? toneCurve : nil,
                colorMixer: mixerActive ? colorMixer : nil,
                pointColor: pointActive ? pointColor : nil,
                visualizeSwatch: activeVisualizeSwatch
            )
            cache.setObject(cubeData as NSData, forKey: cacheKey)
        }

        let cubeFilter = CIFilter.colorCubeWithColorSpace()
        cubeFilter.inputImage = image
        cubeFilter.cubeDimension = Float(dimension)
        cubeFilter.cubeData = cubeData
        cubeFilter.colorSpace = displayP3ColorSpace
        cubeFilter.extrapolate = true
        return cubeFilter.outputImage?.cropped(to: image.extent) ?? image
    }

    func computeLuminanceHistogram(
        from ciImage: CIImage,
        ciContext: CIContext,
        bins: Int = 64
    ) -> [Float] {
        guard bins >= 8, !ciImage.extent.isEmpty else { return [] }
        let histFilter = CIFilter.areaHistogram()
        histFilter.inputImage = ciImage
        histFilter.extent = ciImage.extent
        histFilter.scale = 1.0
        histFilter.count = bins
        guard let output = histFilter.outputImage else { return [] }

        var rgba = [UInt8](repeating: 0, count: bins * 4)
        ciContext.render(
            output,
            toBitmap: &rgba,
            rowBytes: bins * 4,
            bounds: CGRect(x: 0, y: 0, width: bins, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )

        var values = [Float](repeating: 0, count: bins)
        var peak: Float = 0.0001
        for i in 0..<bins {
            let base = i * 4
            let r = Float(rgba[base])
            let g = Float(rgba[base + 1])
            let b = Float(rgba[base + 2])
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            values[i] = lum
            if lum > peak { peak = lum }
        }
        return values.map { min(max($0 / peak, 0), 1) }
    }

    func computeRGBHistogram(
        from ciImage: CIImage,
        ciContext: CIContext,
        bins: Int = 64
    ) -> PhotoRGBHistogram {
        guard bins >= 8, !ciImage.extent.isEmpty else { return .empty }
        let histFilter = CIFilter.areaHistogram()
        histFilter.inputImage = ciImage
        histFilter.extent = ciImage.extent
        histFilter.scale = 1.0
        histFilter.count = bins
        guard let output = histFilter.outputImage else { return .empty }

        var rgba = [Float](repeating: 0, count: bins * 4)
        ciContext.render(
            output,
            toBitmap: &rgba,
            rowBytes: bins * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: 0, y: 0, width: bins, height: 1),
            format: .RGBAf,
            colorSpace: nil
        )

        var rRaw = [Float](repeating: 0, count: bins)
        var gRaw = [Float](repeating: 0, count: bins)
        var bRaw = [Float](repeating: 0, count: bins)
        var lRaw = [Float](repeating: 0, count: bins)

        var rSum: Float = 0
        var gSum: Float = 0
        var bSum: Float = 0

        for i in 0..<bins {
            let base = i * 4
            let r = max(0, rgba[base])
            let g = max(0, rgba[base + 1])
            let b = max(0, rgba[base + 2])
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            rRaw[i] = r
            gRaw[i] = g
            bRaw[i] = b
            lRaw[i] = lum
            rSum += r
            gSum += g
            bSum += b
        }

        let clipThreshold: Float = 0.002
        let safeRSum = max(rSum, 1e-6)
        let safeGSum = max(gSum, 1e-6)
        let safeBSum = max(bSum, 1e-6)

        let shadowClip = (rRaw[0] / safeRSum > clipThreshold)
            || (gRaw[0] / safeGSum > clipThreshold)
            || (bRaw[0] / safeBSum > clipThreshold)
        let last = bins - 1
        let highlightClip = (rRaw[last] / safeRSum > clipThreshold)
            || (gRaw[last] / safeGSum > clipThreshold)
            || (bRaw[last] / safeBSum > clipThreshold)

        // Normalize primarily against interior bins (1..<(bins-1)) so extreme shadow/highlight spikes
        // do not flatten the midtone waveform.
        var interiorPeak: Float = 0
        for i in 1..<last {
            interiorPeak = max(interiorPeak, rRaw[i], gRaw[i], bRaw[i], lRaw[i])
        }
        var overallPeak = interiorPeak
        overallPeak = max(overallPeak, rRaw[0], gRaw[0], bRaw[0], lRaw[0])
        overallPeak = max(overallPeak, rRaw[last], gRaw[last], bRaw[last], lRaw[last])
        let normPeak = max(interiorPeak > 1e-6 ? interiorPeak : overallPeak, 1e-6)

        func normalizeAndSmooth(_ raw: [Float]) -> [Float] {
            let norm = raw.map { min(max($0 / normPeak, 0), 1) }
            guard norm.count >= 3 else { return norm }
            var smoothed = norm
            for i in 1..<(norm.count - 1) {
                smoothed[i] = 0.2 * norm[i - 1] + 0.6 * norm[i] + 0.2 * norm[i + 1]
            }
            return smoothed
        }

        return PhotoRGBHistogram(
            red: normalizeAndSmooth(rRaw),
            green: normalizeAndSmooth(gRaw),
            blue: normalizeAndSmooth(bRaw),
            luma: normalizeAndSmooth(lRaw),
            hasShadowClipping: shadowClip,
            hasHighlightClipping: highlightClip
        )
    }

    // MARK: - Cube Generation

    private func buildCubeData(
        dimension dim: Int,
        toneCurve: ToneCurveSettings?,
        colorMixer: PhotoColorMixerSettings?,
        pointColor: PhotoPointColorSettings?,
        visualizeSwatch: PhotoPointColorSwatch?
    ) -> Data {
        let denom = Double(dim - 1)
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)

        let rgbTable = toneCurve.map { MonotoneCubicSpline.buildTable(points: $0.rgb) }
        let rTable = toneCurve.map { MonotoneCubicSpline.buildTable(points: $0.red) }
        let gTable = toneCurve.map { MonotoneCubicSpline.buildTable(points: $0.green) }
        let bTable = toneCurve.map { MonotoneCubicSpline.buildTable(points: $0.blue) }
        let refineSat = (toneCurve?.refineSaturation ?? 0.0) / 100.0

        let bandAdjustments: [(center: Double, adj: HSLBandAdjustment)] = colorMixer.map { mixer in
            HSLColorBand.allCases.compactMap { band in
                let adj = mixer[band]
                return adj.isDefault ? nil : (band.hueCenterDegrees, adj)
            }
        } ?? []

        let activeSwatches = pointColor?.swatches.filter { !$0.isDefault } ?? []

        var offset = 0
        for bIdx in 0..<dim {
            let b0 = Double(bIdx) / denom
            for gIdx in 0..<dim {
                let g0 = Double(gIdx) / denom
                for rIdx in 0..<dim {
                    let r0 = Double(rIdx) / denom

                    var r = r0
                    var g = g0
                    var b = b0

                    // 1. Tone Curve (RGB + refineSaturation + R/G/B channels)
                    if let rgbT = rgbTable, let rT = rTable, let gT = gTable, let bT = bTable {
                        var r1 = sampleTable(rgbT, at: r)
                        var g1 = sampleTable(rgbT, at: g)
                        var b1 = sampleTable(rgbT, at: b)

                        if refineSat > 0.001 {
                            let y0 = 0.2126 * r + 0.7152 * g + 0.0722 * b
                            let y1 = 0.2126 * r1 + 0.7152 * g1 + 0.0722 * b1
                            if y0 > 1e-5 {
                                let ratio = y1 / y0
                                let lr = min(max(r * ratio, 0.0), 1.0)
                                let lg = min(max(g * ratio, 0.0), 1.0)
                                let lb = min(max(b * ratio, 0.0), 1.0)
                                let t = refineSat * 0.85
                                r1 = r1 + (lr - r1) * t
                                g1 = g1 + (lg - g1) * t
                                b1 = b1 + (lb - b1) * t
                            }
                        }

                        r = sampleTable(rT, at: r1)
                        g = sampleTable(gT, at: g1)
                        b = sampleTable(bT, at: b1)
                    }

                    // 2. 8-Color HSL Mixer
                    if !bandAdjustments.isEmpty {
                        var hsl = PhotoHSLColor(r: r, g: g, b: b)
                        let chromaGuard = smoothstep(0.02, 0.14, hsl.s)
                        if chromaGuard > 0.001 {
                            var hueDelta = 0.0
                            var satDelta = 0.0
                            var lumDelta = 0.0
                            for (center, adj) in bandAdjustments {
                                let dist = circularHueDistance(hsl.h, center)
                                if dist < 48.0 {
                                    let w = smoothstep(48.0, 0.0, dist)
                                    hueDelta += w * (adj.hue / 100.0) * 26.0
                                    satDelta += w * (adj.saturation / 100.0)
                                    lumDelta += w * (adj.luminance / 100.0) * 0.30
                                }
                            }
                            hsl = PhotoHSLColor(
                                h: hsl.h + hueDelta * chromaGuard,
                                s: min(max(hsl.s * (1.0 + satDelta * chromaGuard), 0.0), 1.0),
                                l: min(max(hsl.l + lumDelta * (0.25 + 0.75 * chromaGuard), 0.0), 1.0)
                            )
                            let converted = hsl.toRGB()
                            r = converted.r
                            g = converted.g
                            b = converted.b
                        }
                    }

                    // 3. Point Color + optional Visualize Range
                    if !activeSwatches.isEmpty || visualizeSwatch != nil {
                        let baseHSL = PhotoHSLColor(r: r, g: g, b: b)
                        var visWeight = 1.0
                        if let vis = visualizeSwatch {
                            visWeight = swatchWeight(pixel: baseHSL, swatch: vis)
                        }

                        if !activeSwatches.isEmpty {
                            var hueShift = 0.0
                            var satScale = 0.0
                            var lumShift = 0.0
                            for swatch in activeSwatches {
                                let w = swatchWeight(pixel: baseHSL, swatch: swatch)
                                if w > 0.001 {
                                    hueShift += w * (swatch.hueShift / 100.0) * 35.0
                                    satScale += w * (swatch.saturationShift / 100.0)
                                    lumShift += w * (swatch.luminanceShift / 100.0) * 0.32
                                }
                            }
                            let shifted = PhotoHSLColor(
                                h: baseHSL.h + hueShift,
                                s: min(max(baseHSL.s * (1.0 + satScale), 0.0), 1.0),
                                l: min(max(baseHSL.l + lumShift, 0.0), 1.0)
                            )
                            let rgbOut = shifted.toRGB()
                            r = rgbOut.r
                            g = rgbOut.g
                            b = rgbOut.b
                        }

                        if visualizeSwatch != nil {
                            let gray = 0.2126 * r + 0.7152 * g + 0.0722 * b
                            r = gray + (r - gray) * visWeight
                            g = gray + (g - gray) * visWeight
                            b = gray + (b - gray) * visWeight
                        }
                    }

                    floats[offset] = Float(r)
                    floats[offset + 1] = Float(g)
                    floats[offset + 2] = Float(b)
                    floats[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private func swatchWeight(pixel: PhotoHSLColor, swatch: PhotoPointColorSwatch) -> Double {
        let rangeScale = 0.25 + (swatch.range / 100.0) * 1.50
        let dh = circularHueDistance(pixel.h, swatch.sampledColorHSL.h) / (22.0 * rangeScale)
        let ds = abs(pixel.s - swatch.sampledColorHSL.s) / (0.32 * rangeScale)
        let dl = abs(pixel.l - swatch.sampledColorHSL.l) / (0.38 * rangeScale)
        let dist = sqrt(dh * dh + ds * ds + dl * dl)
        let satFloor = smoothstep(0.03, 0.10, max(pixel.s, swatch.sampledColorHSL.s * 0.5))
        return smoothstep(1.0, 0.0, dist) * satFloor
    }

    private func sampleTable(_ table: [Float], at x: Double) -> Double {
        let clamped = min(max(x, 0.0), 1.0)
        let scaled = clamped * Double(table.count - 1)
        let lo = Int(scaled)
        let hi = min(lo + 1, table.count - 1)
        let frac = scaled - Double(lo)
        let vLo = Double(table[lo])
        let vHi = Double(table[hi])
        return vLo + (vHi - vLo) * frac
    }

    private func circularHueDistance(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? 360.0 - diff : diff
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        if abs(edge1 - edge0) < 1e-8 { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private func makeCacheKey(
        dimension: Int,
        toneCurve: ToneCurveSettings,
        colorMixer: PhotoColorMixerSettings,
        pointColor: PhotoPointColorSettings,
        visualizeID: UUID?
    ) -> NSString {
        var hasher = Hasher()
        hasher.combine(dimension)
        hasher.combine(toneCurve)
        hasher.combine(colorMixer)
        hasher.combine(pointColor)
        hasher.combine(visualizeID)
        return "lut_\(hasher.finalize())" as NSString
    }
}
