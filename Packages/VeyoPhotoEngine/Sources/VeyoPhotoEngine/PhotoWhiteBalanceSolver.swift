import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Boundary warning emitted when the white balance eyedropper samples clipped highlights or crushed blacks.
public enum PhotoWhiteBalanceBoundaryWarning: Equatable, Sendable {
    case highlightClipped
    case shadowClipped

    public var message: String {
        switch self {
        case .highlightClipped:
            return "取样区域过曝，请移至未过曝的中性白/灰区域"
        case .shadowClipped:
            return "取样区域过暗，请移至亮度适中的中性白/灰区域"
        }
    }
}

/// Result of solving white balance `(temperature, tint)` from a sampled neutral patch.
public struct PhotoWhiteBalanceSampleResult: Equatable, Sendable {
    public let temperature: Double
    public let tint: Double
    public let sampledR: Double
    public let sampledG: Double
    public let sampledB: Double
    public let boundaryWarning: PhotoWhiteBalanceBoundaryWarning?

    public init(
        temperature: Double,
        tint: Double,
        sampledR: Double,
        sampledG: Double,
        sampledB: Double,
        boundaryWarning: PhotoWhiteBalanceBoundaryWarning? = nil
    ) {
        self.temperature = temperature
        self.tint = tint
        self.sampledR = sampledR
        self.sampledG = sampledG
        self.sampledB = sampledB
        self.boundaryWarning = boundaryWarning
    }
}

/// Deterministic white balance solver aligned 1:1 with `PhotoEngine`'s `CITemperatureAndTint` pipeline.
final class PhotoWhiteBalanceSolver: @unchecked Sendable {
    private static let highlightClipThreshold: Double = 0.985
    private static let shadowClipThreshold: Double = 0.04

    /// Samples a 5x5 pixel average RGB in Display P3 `[0, 1]` around `normalizedPoint` (top-left origin).
    func sample5x5AverageRGB(
        at normalizedPoint: CGPoint,
        in cgImage: CGImage,
        displayP3ColorSpace: CGColorSpace
    ) -> (r: Double, g: Double, b: Double) {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return (0.5, 0.5, 0.5) }

        let nx = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let ny = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let px = min(max(Int((nx * Double(width)).rounded()), 0), width - 1)
        let py = min(max(Int((ny * Double(height)).rounded()), 0), height - 1)

        let left = max(0, px - 2)
        let top = max(0, py - 2)
        let sampleRect = CGRect(
            x: left,
            y: top,
            width: min(5, width - left),
            height: min(5, height - top)
        )

        guard let patch = cgImage.cropping(to: sampleRect) else {
            return (0.5, 0.5, 0.5)
        }

        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: displayP3ColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0.5, 0.5, 0.5)
        }

        ctx.interpolationQuality = .high
        ctx.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (
            r: Double(pixel[0]) / 255.0,
            g: Double(pixel[1]) / 255.0,
            b: Double(pixel[2]) / 255.0
        )
    }

    /// Samples a 5x5 patch at `normalizedPoint` on a WB-neutral base image and solves `(temperature, tint)` in `-100...100`.
    func solve(
        at normalizedPoint: CGPoint,
        in baseCGImage: CGImage,
        ciContext: CIContext,
        displayP3ColorSpace: CGColorSpace
    ) -> PhotoWhiteBalanceSampleResult {
        let rgb = sample5x5AverageRGB(
            at: normalizedPoint,
            in: baseCGImage,
            displayP3ColorSpace: displayP3ColorSpace
        )
        return solveFromRGB(
            r: rgb.r,
            g: rgb.g,
            b: rgb.b,
            ciContext: ciContext,
            displayP3ColorSpace: displayP3ColorSpace
        )
    }

    /// Solves `(temperature, tint)` in `-100...100` to neutralize `(r, g, b)` through `CITemperatureAndTint`.
    func solveFromRGB(
        r: Double,
        g: Double,
        b: Double,
        ciContext: CIContext,
        displayP3ColorSpace: CGColorSpace
    ) -> PhotoWhiteBalanceSampleResult {
        let maxChannel = max(r, max(g, b))
        if maxChannel >= Self.highlightClipThreshold {
            return PhotoWhiteBalanceSampleResult(
                temperature: 0,
                tint: 0,
                sampledR: r,
                sampledG: g,
                sampledB: b,
                boundaryWarning: .highlightClipped
            )
        }
        if maxChannel <= Self.shadowClipThreshold {
            return PhotoWhiteBalanceSampleResult(
                temperature: 0,
                tint: 0,
                sampledR: r,
                sampledG: g,
                sampledB: b,
                boundaryWarning: .shadowClipped
            )
        }

        let solved = optimizeTemperatureAndTint(
            r: r,
            g: g,
            b: b,
            ciContext: ciContext,
            displayP3ColorSpace: displayP3ColorSpace
        )
        return PhotoWhiteBalanceSampleResult(
            temperature: solved.temperature,
            tint: solved.tint,
            sampledR: r,
            sampledG: g,
            sampledB: b,
            boundaryWarning: nil
        )
    }

    /// Estimates natural Auto White Balance using near-neutral midtone pixels from a WB-neutral base image.
    func solveAutoWhiteBalance(
        in baseCGImage: CGImage,
        ciContext: CIContext,
        displayP3ColorSpace: CGColorSpace
    ) -> (temperature: Double, tint: Double) {
        let gridSize = 64
        var buffer = [UInt8](repeating: 0, count: gridSize * gridSize * 4)
        guard let ctx = CGContext(
            data: &buffer,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize * 4,
            space: displayP3ColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0, 0)
        }

        ctx.interpolationQuality = .medium
        ctx.draw(baseCGImage, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        var neutralR = 0.0
        var neutralG = 0.0
        var neutralB = 0.0
        var neutralWeight = 0.0

        var fallbackR = 0.0
        var fallbackG = 0.0
        var fallbackB = 0.0
        var fallbackCount = 0.0

        let pixelCount = gridSize * gridSize
        for i in 0..<pixelCount {
            let base = i * 4
            let r = Double(buffer[base]) / 255.0
            let g = Double(buffer[base + 1]) / 255.0
            let b = Double(buffer[base + 2]) / 255.0

            let hi = max(r, max(g, b))
            let lo = min(r, min(g, b))
            guard hi > 0.08 && hi < 0.96 else { continue }

            fallbackR += r
            fallbackG += g
            fallbackB += b
            fallbackCount += 1.0

            let chroma = (hi - lo) / max(hi, 0.001)
            if chroma <= 0.38 {
                let w = max(0.05, 1.0 - chroma / 0.38)
                neutralR += r * w
                neutralG += g * w
                neutralB += b * w
                neutralWeight += w
            }
        }

        let avgR: Double
        let avgG: Double
        let avgB: Double
        if neutralWeight >= 20.0 {
            avgR = neutralR / neutralWeight
            avgG = neutralG / neutralWeight
            avgB = neutralB / neutralWeight
        } else if fallbackCount >= 1.0 {
            avgR = fallbackR / fallbackCount
            avgG = fallbackG / fallbackCount
            avgB = fallbackB / fallbackCount
        } else {
            return (0, 0)
        }

        let solved = optimizeTemperatureAndTint(
            r: avgR,
            g: avgG,
            b: avgB,
            ciContext: ciContext,
            displayP3ColorSpace: displayP3ColorSpace
        )
        // Mild naturalness damping so Auto WB removes casts without flattening golden-hour scenes.
        let naturalTemp = min(max((solved.temperature * 0.85).rounded(), -45.0), 45.0)
        let naturalTint = min(max((solved.tint * 0.85).rounded(), -30.0), 30.0)
        return (naturalTemp, naturalTint)
    }

    // MARK: - Exact CoreImage CITemperatureAndTint 2D Pattern-Search Solver

    private func optimizeTemperatureAndTint(
        r: Double,
        g: Double,
        b: Double,
        ciContext: CIContext,
        displayP3ColorSpace: CGColorSpace
    ) -> (temperature: Double, tint: Double) {
        let unitExtent = CGRect(x: 0, y: 0, width: 1, height: 1)
        let color = CIColor(
            red: CGFloat(r),
            green: CGFloat(g),
            blue: CGFloat(b),
            alpha: 1.0,
            colorSpace: displayP3ColorSpace
        ) ?? CIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b))
        let pixelImage = CIImage(color: color).cropped(to: unitExtent)

        let filter = CIFilter.temperatureAndTint()
        filter.inputImage = pixelImage
        filter.targetNeutral = CIVector(x: 6500, y: 0)

        var floatPixel = [Float](repeating: 0, count: 4)

        func evaluateCost(temperature: Double, tint: Double) -> Double {
            let sourceKelvin = CGFloat(6500.0 + temperature * 28.0)
            let sourceTint = CGFloat(-tint * 0.9)
            filter.neutral = CIVector(x: max(2200, min(12000, sourceKelvin)), y: sourceTint)
            guard let output = filter.outputImage else { return .greatestFiniteMagnitude }

            ciContext.render(
                output,
                toBitmap: &floatPixel,
                rowBytes: 16,
                bounds: unitExtent,
                format: .RGBAf,
                colorSpace: displayP3ColorSpace
            )
            let ro = Double(floatPixel[0])
            let go = Double(floatPixel[1])
            let bo = Double(floatPixel[2])
            let mean = max(0.01, (ro + go + bo) / 3.0)
            let dr = (ro - mean) / mean
            let dg = (go - mean) / mean
            let db = (bo - mean) / mean
            return dr * dr + dg * dg + db * db
        }

        // Warm-start guess from initial RGB imbalance
        let denom = max(0.05, g)
        var bestTemp = min(max(((b - r) / denom) * 75.0, -100.0), 100.0)
        var bestTint = min(max(((g - 0.5 * (r + b)) / denom) * 95.0, -100.0), 100.0)
        var bestCost = evaluateCost(temperature: bestTemp, tint: bestTint)

        let zeroCost = evaluateCost(temperature: 0, tint: 0)
        if zeroCost < bestCost {
            bestTemp = 0
            bestTint = 0
            bestCost = zeroCost
        }

        // Multi-scale 2D pattern search (converges within ~0.5 unit in < 2ms)
        let steps: [Double] = [32.0, 16.0, 8.0, 4.0, 2.0, 1.0, 0.5]
        let directions: [(Double, Double)] = [(1, 0), (-1, 0), (0, 1), (0, -1)]

        for step in steps {
            var improved = true
            var guardCount = 0
            while improved && guardCount < 6 {
                improved = false
                guardCount += 1
                for (dt, dn) in directions {
                    let candTemp = min(max(bestTemp + dt * step, -100.0), 100.0)
                    let candTint = min(max(bestTint + dn * step, -100.0), 100.0)
                    if abs(candTemp - bestTemp) < 1e-6 && abs(candTint - bestTint) < 1e-6 {
                        continue
                    }
                    let cost = evaluateCost(temperature: candTemp, tint: candTint)
                    if cost < bestCost - 1e-9 {
                        bestCost = cost
                        bestTemp = candTemp
                        bestTint = candTint
                        improved = true
                    }
                }
            }
            if bestCost < 1e-6 {
                break
            }
        }

        return (
            temperature: min(max(bestTemp.rounded(), -100.0), 100.0),
            tint: min(max(bestTint.rounded(), -100.0), 100.0)
        )
    }
}
