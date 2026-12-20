import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Framing category derived from detected face count and primary face area ratio.
public enum PortraitFraming: String, Codable, Equatable, Hashable, Sendable {
    case none
    case closeUp
    case halfBody
    case environmental
    case group
}

/// Objective portrait detection and face-region luminance/warmth summary produced by Apple Vision.
public struct PortraitContext: Codable, Equatable, Hashable, Sendable {
    public let hasPortrait: Bool
    public let faceCount: Int
    public let framing: PortraitFraming
    public let faceMeanLuma: Double?
    public let faceWarmth: Double?

    public static let none = PortraitContext(
        hasPortrait: false,
        faceCount: 0,
        framing: .none,
        faceMeanLuma: nil,
        faceWarmth: nil
    )

    public init(
        hasPortrait: Bool,
        faceCount: Int,
        framing: PortraitFraming,
        faceMeanLuma: Double?,
        faceWarmth: Double?
    ) {
        self.hasPortrait = hasPortrait
        self.faceCount = faceCount
        self.framing = framing
        self.faceMeanLuma = faceMeanLuma
        self.faceWarmth = faceWarmth
    }

    public var displayBadge: String? {
        switch framing {
        case .none:
            return nil
        case .closeUp:
            return "人像 · 特写"
        case .halfBody:
            return "人像 · 半身"
        case .environmental:
            return "人像 · 环境"
        case .group:
            return "人像 · 合照"
        }
    }
}

/// Synchronous, background-safe Apple Vision portrait detector & face pixel sampler.
/// Intended to be invoked off the main actor (e.g. from `Task.detached`).
public struct PhotoPortraitAnalyzer: Sendable {
    public init() {}

    public func analyze(
        ciImage: CIImage,
        ciContext: CIContext,
        maxLongEdge: CGFloat = 320
    ) -> PortraitContext {
        autoreleasepool {
            let extent = ciImage.extent
            guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
                return .none
            }

            let originNormalized = (abs(extent.origin.x) > 0.001 || abs(extent.origin.y) > 0.001)
                ? ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
                : ciImage

            let longEdge = max(originNormalized.extent.width, originNormalized.extent.height)
            let scaledImage: CIImage
            if longEdge > maxLongEdge && maxLongEdge > 0 {
                let scale = maxLongEdge / longEdge
                scaledImage = originNormalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            } else {
                scaledImage = originNormalized
            }

            let width = max(1, Int(scaledImage.extent.width.rounded(.down)))
            let height = max(1, Int(scaledImage.extent.height.rounded(.down)))
            guard width >= 2, height >= 2 else { return .none }

            let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let renderRect = CGRect(x: 0, y: 0, width: width, height: height)
            guard let cgImage = ciContext.createCGImage(
                scaledImage,
                from: renderRect,
                format: .RGBA8,
                colorSpace: srgbColorSpace
            ) else {
                return .none
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let faceRequest = VNDetectFaceRectanglesRequest()
            do {
                try handler.perform([faceRequest])
            } catch {
                return .none
            }

            let faces = (faceRequest.results ?? [])
                .filter { $0.boundingBox.width > 0.001 && $0.boundingBox.height > 0.001 }
                .sorted {
                    ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height)
                }

            if faces.isEmpty {
                let humanRequest = VNDetectHumanRectanglesRequest()
                humanRequest.upperBodyOnly = false
                do {
                    try handler.perform([humanRequest])
                } catch {
                    return .none
                }

                let hasHuman = (humanRequest.results ?? []).contains { $0.confidence >= 0.5 }
                if hasHuman {
                    return PortraitContext(
                        hasPortrait: true,
                        faceCount: 0,
                        framing: .environmental,
                        faceMeanLuma: nil,
                        faceWarmth: nil
                    )
                }
                return .none
            }

            let faceCount = faces.count
            let primaryBox = faces[0].boundingBox
            let primaryAreaRatio = Double(primaryBox.width * primaryBox.height)
            let framing: PortraitFraming
            if faceCount >= 2 {
                framing = .group
            } else if primaryAreaRatio >= 0.08 {
                framing = .closeUp
            } else if primaryAreaRatio >= 0.025 {
                framing = .halfBody
            } else {
                framing = .environmental
            }

            let (faceMeanLuma, faceWarmth) = sampleFaceMetrics(
                in: cgImage,
                faces: Array(faces.prefix(2)),
                colorSpace: srgbColorSpace
            )

            return PortraitContext(
                hasPortrait: true,
                faceCount: faceCount,
                framing: framing,
                faceMeanLuma: faceMeanLuma,
                faceWarmth: faceWarmth
            )
        }
    }

    private func sampleFaceMetrics(
        in cgImage: CGImage,
        faces: [VNFaceObservation],
        colorSpace: CGColorSpace
    ) -> (meanLuma: Double?, meanWarmth: Double?) {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0, !faces.isEmpty else {
            return (nil, nil)
        }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return (nil, nil) }

        let wf = Double(width)
        let hf = Double(height)
        var lumaSum = 0.0
        var warmthSum = 0.0
        var sampleCount = 0

        for face in faces {
            let box = face.boundingBox
            let inner = box.insetBy(dx: box.width * 0.10, dy: box.height * 0.10)
            guard inner.width > 0, inner.height > 0 else { continue }

            // Convert Vision normalized bottom-left coordinates into top-left CGContext pixel bounds.
            let minX = max(0, min(width - 1, Int(floor(Double(inner.minX) * wf))))
            let maxX = max(minX + 1, min(width, Int(ceil(Double(inner.maxX) * wf))))
            let minY = max(0, min(height - 1, Int(floor((1.0 - Double(inner.maxY)) * hf))))
            let maxY = max(minY + 1, min(height, Int(ceil((1.0 - Double(inner.minY)) * hf))))

            for y in minY..<maxY {
                let rowOffset = y * bytesPerRow
                for x in minX..<maxX {
                    let idx = rowOffset + x * 4
                    let r = Double(pixels[idx]) / 255.0
                    let g = Double(pixels[idx + 1]) / 255.0
                    let b = Double(pixels[idx + 2]) / 255.0
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let sumRGB = r + g + b
                    let warmth = sumRGB > 0.01 ? ((r - b) / sumRGB) : 0.0
                    lumaSum += luma
                    warmthSum += warmth
                    sampleCount += 1
                }
            }
        }

        guard sampleCount > 0 else { return (nil, nil) }
        let count = Double(sampleCount)
        return (lumaSum / count, warmthSum / count)
    }
}
