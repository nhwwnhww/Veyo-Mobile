import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import VeyoMobileCore
import Vision

/// How a still photo was decoded in VeyoPhotoEngine.
public enum PhotoDecodeMode: String, Sendable, Equatable {
    case rawFull
    case embeddedPreviewFallback
    case standardImage

    public var badgeText: String? {
        switch self {
        case .rawFull: return nil
        case .embeddedPreviewFallback: return "預覽模式"
        case .standardImage: return nil
        }
    }
}

/// Decoded proxy image ready for 60fps interactive CoreImage + Metal grading and cropping.
public struct PhotoProxyPayload: @unchecked Sendable {
    public let proxyCIImage: CIImage
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let decodeMode: PhotoDecodeMode
    public let formatBadge: String
    public let specBadge: String

    public init(
        proxyCIImage: CIImage,
        sourceWidth: Int,
        sourceHeight: Int,
        decodeMode: PhotoDecodeMode,
        formatBadge: String,
        specBadge: String
    ) {
        self.proxyCIImage = proxyCIImage
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.decodeMode = decodeMode
        self.formatBadge = formatBadge
        self.specBadge = specBadge
    }
}

/// Result of exporting a graded & cropped full-resolution still photo.
public struct PhotoExportResult: Sendable {
    public let outputURL: URL
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSizeBytes: Int64
    public let usedPreviewFallback: Bool

    public init(
        outputURL: URL,
        pixelWidth: Int,
        pixelHeight: Int,
        fileSizeBytes: Int64,
        usedPreviewFallback: Bool
    ) {
        self.outputURL = outputURL
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSizeBytes = fileSizeBytes
        self.usedPreviewFallback = usedPreviewFallback
    }
}

public enum PhotoEngineError: LocalizedError, Sendable {
    case unreadableImage(String)
    case unsupportedExportFormat
    case renderFailed
    case destinationCreationFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let name):
            return "無法解析照片檔案：\(name)"
        case .unsupportedExportFormat:
            return "此裝置不支援所選導出格式。"
        case .renderFailed:
            return "照片渲染失敗，請確認儲存空間與來源連線。"
        case .destinationCreationFailed:
            return "無法寫入導出照片檔案。"
        }
    }
}

/// GPU-backed iOS CoreImage + Metal photo decoder, non-destructive grader, and full-res exporter.
/// Zero CLibRaw / AppKit dependencies; shares the app's MTLDevice.
public final class PhotoEngine: @unchecked Sendable {
    private final class MaskBox: @unchecked Sendable {
        let image: CIImage
        init(_ image: CIImage) { self.image = image }
    }

    public let metalDevice: MTLDevice
    public let ciContext: CIContext
    private let workingColorSpace: CGColorSpace
    private let displayP3ColorSpace: CGColorSpace

    /// Optional CoreML segmentation model override for `.sky` masks; when nil, uses CoreImage sky heuristic.
    public var skySegmentationModel: VNCoreMLModel?

    private let maskCache: NSCache<NSString, MaskBox> = {
        let cache = NSCache<NSString, MaskBox>()
        cache.countLimit = 12
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device else {
            fatalError("Metal device unavailable on this iOS device.")
        }
        let workingCS = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.linearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let p3CS = CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.metalDevice = device
        self.workingColorSpace = workingCS
        self.displayP3ColorSpace = p3CS
        self.ciContext = CIContext(
            mtlDevice: device,
            options: [
                .workingColorSpace: workingCS,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: true,
                .name: "VeyoPhotoEngine"
            ]
        )
    }

    // MARK: - Media Bin Metadata & Thumbnails

    public func probeSpecBadge(from url: URL) -> String {
        let ext = url.pathExtension
        let badge = PhotoSupportedFormats.formatBadge(forFileExtension: ext)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return badge
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dims = orientedDimensions(from: props)
        if let dims, dims.width > 0, dims.height > 0 {
            let mp = Double(dims.width * dims.height) / 1_000_000.0
            let mpText = String(format: "%.0fMP", mp.rounded())
            return "\(badge) · \(mpText)"
        }
        return badge
    }

    public func generateThumbnail(from url: URL, maxPixelSize: Int = 360) -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return cgImage
            }
        }
        if PhotoSupportedFormats.isRAWExtension(url.pathExtension),
           let rawFilter = CIRAWFilter(imageURL: url) {
            let nativeMax = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
            if nativeMax > 0 {
                rawFilter.scaleFactor = Float(min(1.0, CGFloat(maxPixelSize) / nativeMax))
            }
            rawFilter.isDraftModeEnabled = true
            if let out = rawFilter.outputImage {
                return ciContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: displayP3ColorSpace)
            }
        }
        return nil
    }

    public func generateThumbnail(from data: Data, fileExtension: String, maxPixelSize: Int = 360) -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return cgImage
            }
        }
        if PhotoSupportedFormats.isRAWExtension(fileExtension),
           let rawFilter = CIRAWFilter(
               imageData: data,
               identifierHint: PhotoSupportedFormats.typeIdentifierHint(forFileExtension: fileExtension)
           ) {
            let nativeMax = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
            if nativeMax > 0 {
                rawFilter.scaleFactor = Float(min(1.0, CGFloat(maxPixelSize) / nativeMax))
            }
            rawFilter.isDraftModeEnabled = true
            if let out = rawFilter.outputImage {
                return ciContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: displayP3ColorSpace)
            }
        }
        return nil
    }

    // MARK: - Proxy Decode (~2048px GPU Cache)

    public func decodeProxy(from url: URL, maxLongEdge: CGFloat = 2048) throws -> PhotoProxyPayload {
        let filename = url.lastPathComponent
        let ext = url.pathExtension
        let formatBadge = PhotoSupportedFormats.formatBadge(forFileExtension: ext)
        let isRAW = PhotoSupportedFormats.isRAWExtension(ext)

        if isRAW {
            if let rawFilter = CIRAWFilter(imageURL: url) {
                let nativeW = Int(rawFilter.nativeSize.width.rounded())
                let nativeH = Int(rawFilter.nativeSize.height.rounded())
                let maxNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                if maxNative > 0 {
                    rawFilter.scaleFactor = Float(min(1.0, maxLongEdge / maxNative))
                }
                rawFilter.isDraftModeEnabled = false
                if let output = rawFilter.outputImage, output.extent.width > 0, output.extent.height > 0 {
                    let oriented = normalizeOrigin(output)
                    let sourceW = max(nativeW, Int(oriented.extent.width.rounded()))
                    let sourceH = max(nativeH, Int(oriented.extent.height.rounded()))
                    let spec = makeSpecBadge(formatBadge: formatBadge, width: sourceW, height: sourceH, suffix: "RAW")
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: sourceW,
                        sourceHeight: sourceH,
                        decodeMode: .rawFull,
                        formatBadge: formatBadge,
                        specBadge: spec
                    )
                } else if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                    let oriented = normalizeOrigin(preview)
                    let w = max(nativeW, Int(oriented.extent.width.rounded()))
                    let h = max(nativeH, Int(oriented.extent.height.rounded()))
                    let spec = makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽")
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: w,
                        sourceHeight: h,
                        decodeMode: .embeddedPreviewFallback,
                        formatBadge: formatBadge,
                        specBadge: spec
                    )
                }
            }
            if let fallback = decodeEmbeddedPreviewFallback(fromURL: url, maxLongEdge: Int(maxLongEdge)) {
                let w = Int(fallback.extent.width.rounded())
                let h = Int(fallback.extent.height.rounded())
                let spec = makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽")
                return PhotoProxyPayload(
                    proxyCIImage: fallback,
                    sourceWidth: w,
                    sourceHeight: h,
                    decodeMode: .embeddedPreviewFallback,
                    formatBadge: formatBadge,
                    specBadge: spec
                )
            }
            throw PhotoEngineError.unreadableImage(filename)
        }

        // Standard HEIC / JPEG / PNG / TIFF
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw PhotoEngineError.unreadableImage(filename)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let nativeDims = orientedDimensions(from: props)

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxLongEdge),
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let proxyCG = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            let ci = normalizeOrigin(CIImage(cgImage: proxyCG))
            let w = nativeDims?.width ?? proxyCG.width
            let h = nativeDims?.height ?? proxyCG.height
            return PhotoProxyPayload(
                proxyCIImage: ci,
                sourceWidth: w,
                sourceHeight: h,
                decodeMode: .standardImage,
                formatBadge: formatBadge,
                specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: nil)
            )
        }

        if let fullCG = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            let orientation = exifOrientation(from: props)
            let ci = normalizeOrigin(CIImage(cgImage: fullCG).oriented(orientation))
            let w = nativeDims?.width ?? Int(ci.extent.width.rounded())
            let h = nativeDims?.height ?? Int(ci.extent.height.rounded())
            return PhotoProxyPayload(
                proxyCIImage: downscaleIfNeeded(ci, maxLongEdge: maxLongEdge),
                sourceWidth: w,
                sourceHeight: h,
                decodeMode: .standardImage,
                formatBadge: formatBadge,
                specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: nil)
            )
        }

        throw PhotoEngineError.unreadableImage(filename)
    }

    public func decodeProxy(
        from data: Data,
        filename: String,
        fileExtension: String,
        maxLongEdge: CGFloat = 2048
    ) throws -> PhotoProxyPayload {
        let formatBadge = PhotoSupportedFormats.formatBadge(forFileExtension: fileExtension)
        let isRAW = PhotoSupportedFormats.isRAWExtension(fileExtension)

        if isRAW {
            let hint = PhotoSupportedFormats.typeIdentifierHint(forFileExtension: fileExtension)
            if let rawFilter = CIRAWFilter(imageData: data, identifierHint: hint) {
                let nativeW = Int(rawFilter.nativeSize.width.rounded())
                let nativeH = Int(rawFilter.nativeSize.height.rounded())
                let maxNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                if maxNative > 0 {
                    rawFilter.scaleFactor = Float(min(1.0, maxLongEdge / maxNative))
                }
                rawFilter.isDraftModeEnabled = false
                if let output = rawFilter.outputImage, output.extent.width > 0, output.extent.height > 0 {
                    let oriented = normalizeOrigin(output)
                    let sourceW = max(nativeW, Int(oriented.extent.width.rounded()))
                    let sourceH = max(nativeH, Int(oriented.extent.height.rounded()))
                    let spec = makeSpecBadge(formatBadge: formatBadge, width: sourceW, height: sourceH, suffix: "RAW")
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: sourceW,
                        sourceHeight: sourceH,
                        decodeMode: .rawFull,
                        formatBadge: formatBadge,
                        specBadge: spec
                    )
                } else if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                    let oriented = normalizeOrigin(preview)
                    let w = max(nativeW, Int(oriented.extent.width.rounded()))
                    let h = max(nativeH, Int(oriented.extent.height.rounded()))
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: w,
                        sourceHeight: h,
                        decodeMode: .embeddedPreviewFallback,
                        formatBadge: formatBadge,
                        specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽")
                    )
                }
            }
            if let fallback = decodeEmbeddedPreviewFallback(fromData: data, maxLongEdge: Int(maxLongEdge)) {
                let w = Int(fallback.extent.width.rounded())
                let h = Int(fallback.extent.height.rounded())
                return PhotoProxyPayload(
                    proxyCIImage: fallback,
                    sourceWidth: w,
                    sourceHeight: h,
                    decodeMode: .embeddedPreviewFallback,
                    formatBadge: formatBadge,
                    specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽")
                )
            }
            throw PhotoEngineError.unreadableImage(filename)
        }

        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw PhotoEngineError.unreadableImage(filename)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let nativeDims = orientedDimensions(from: props)

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxLongEdge),
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let proxyCG = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            let ci = normalizeOrigin(CIImage(cgImage: proxyCG))
            let w = nativeDims?.width ?? proxyCG.width
            let h = nativeDims?.height ?? proxyCG.height
            return PhotoProxyPayload(
                proxyCIImage: ci,
                sourceWidth: w,
                sourceHeight: h,
                decodeMode: .standardImage,
                formatBadge: formatBadge,
                specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: nil)
            )
        }

        throw PhotoEngineError.unreadableImage(filename)
    }

    // MARK: - AI Mask Generation & Bounded Cache

    public func cachedMask(cacheKey: String, kind: PhotoMaskKind) -> CIImage? {
        maskCache.object(forKey: maskCacheKey(cacheKey, kind: kind))?.image
    }

    public func removeCachedMasks(cacheKey: String) {
        for kind in PhotoMaskKind.allCases {
            maskCache.removeObject(forKey: maskCacheKey(cacheKey, kind: kind))
        }
    }

    public func removeAllCachedMasks() {
        maskCache.removeAllObjects()
    }

    /// Generates an edge-refined grayscale mask in unrotated proxy coordinates using Apple Vision + CoreImage.
    public func generateMask(kind: PhotoMaskKind, proxy: PhotoProxyPayload, cacheKey: String) throws -> CIImage? {
        if let hit = cachedMask(cacheKey: cacheKey, kind: kind) {
            return hit
        }

        let sourceCI = normalizeOrigin(proxy.proxyCIImage)
        let extent = sourceCI.extent
        guard extent.width >= 2, extent.height >= 2 else { return nil }

        guard let rawMask = try buildRawMask(kind: kind, sourceCI: sourceCI, proxy: proxy, cacheKey: cacheKey) else {
            return nil
        }

        let fittedRaw = fit(rawMask, to: extent)
        guard maskCoverage(fittedRaw, in: extent) >= 0.004 else {
            return nil
        }

        let refined = refineMaskEdges(fittedRaw, guideImage: sourceCI, extent: extent)

        // Materialize to a bounded 8-bit grayscale CGImage so 60fps grading never re-runs Vision/guided filter.
        let grayCS = CGColorSpaceCreateDeviceGray()
        guard let frozenCG = ciContext.createCGImage(refined, from: extent, format: .L8, colorSpace: grayCS) else {
            return nil
        }
        let frozenCI = normalizeOrigin(CIImage(cgImage: frozenCG))
        let byteCost = Int(extent.width * extent.height)
        maskCache.setObject(MaskBox(frozenCI), forKey: maskCacheKey(cacheKey, kind: kind), cost: byteCost)
        return frozenCI
    }

    private func maskCacheKey(_ cacheKey: String, kind: PhotoMaskKind) -> NSString {
        "\(cacheKey)|\(kind.rawValue)" as NSString
    }

    private func buildRawMask(
        kind: PhotoMaskKind,
        sourceCI: CIImage,
        proxy: PhotoProxyPayload,
        cacheKey: String
    ) throws -> CIImage? {
        let extent = sourceCI.extent

        if kind == .background {
            guard let subjectMask = try generateMask(kind: .subject, proxy: proxy, cacheKey: cacheKey) else {
                return nil
            }
            let invert = CIFilter.colorInvert()
            invert.inputImage = fit(subjectMask, to: extent)
            return invert.outputImage?.cropped(to: extent)
        }

        guard let cgImage = ciContext.createCGImage(
            sourceCI,
            from: extent,
            format: .RGBA8,
            colorSpace: displayP3ColorSpace
        ) else {
            return nil
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])

        switch kind {
        case .subject:
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let obs = request.results?.first, !obs.allInstances.isEmpty else {
                return nil
            }
            let buffer = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
            return CIImage(cvPixelBuffer: buffer)

        case .people:
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try handler.perform([request])
            guard let obs = request.results?.first else {
                return nil
            }
            return CIImage(cvPixelBuffer: obs.pixelBuffer)

        case .sky:
            if let skyModel = skySegmentationModel {
                let request = VNCoreMLRequest(model: skyModel)
                request.imageCropAndScaleOption = .scaleFill
                try handler.perform([request])
                if let obs = request.results?.first as? VNPixelBufferObservation {
                    return CIImage(cvPixelBuffer: obs.pixelBuffer)
                }
            }
            // Fallback connected upper-frame bright/blue low-texture heuristic when no CoreML sky model is attached.
            let subjectExclusion = (try? generateMask(kind: .subject, proxy: proxy, cacheKey: cacheKey))
            return buildSkyHeuristicMask(from: sourceCI, extent: extent, subjectMask: subjectExclusion)

        case .background:
            return nil
        }
    }

    private func buildSkyHeuristicMask(from sourceCI: CIImage, extent: CGRect, subjectMask: CIImage?) -> CIImage? {
        // 1. Luminance & blue preference score = 0.15R + 0.35G + 0.9B - 0.2
        let skyScoreMatrix = CIFilter.colorMatrix()
        skyScoreMatrix.inputImage = sourceCI
        let vec = CIVector(x: 0.15, y: 0.35, z: 0.90, w: 0)
        skyScoreMatrix.rVector = vec
        skyScoreMatrix.gVector = vec
        skyScoreMatrix.bVector = vec
        skyScoreMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        skyScoreMatrix.biasVector = CIVector(x: -0.20, y: -0.20, z: -0.20, w: 0)
        let skyClamp = CIFilter.colorClamp()
        skyClamp.inputImage = skyScoreMatrix.outputImage
        skyClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        skyClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        guard let colorScore = skyClamp.outputImage?.cropped(to: extent) else { return nil }

        // 2. Low-texture mask (invert smoothed edges)
        let gray = CIFilter.colorControls()
        gray.inputImage = sourceCI
        gray.saturation = 0
        let edges = CIFilter.edges()
        edges.inputImage = gray.outputImage
        edges.intensity = 4.0
        let blurEdges = CIFilter.gaussianBlur()
        blurEdges.inputImage = edges.outputImage?.cropped(to: extent)
        blurEdges.radius = 6.0
        let invEdges = CIFilter.colorInvert()
        invEdges.inputImage = blurEdges.outputImage?.cropped(to: extent)
        let smoothClamp = CIFilter.colorClamp()
        smoothClamp.inputImage = invEdges.outputImage
        smoothClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        smoothClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        guard let lowTexture = smoothClamp.outputImage?.cropped(to: extent) else { return nil }

        // 3. Upper-frame vertical prior (top = 1.0 down to 35% height = 0.0)
        let grad = CIFilter.linearGradient()
        grad.point0 = CGPoint(x: extent.midX, y: extent.maxY)
        grad.point1 = CGPoint(x: extent.midX, y: extent.minY + extent.height * 0.35)
        grad.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        grad.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let verticalPrior = grad.outputImage?.cropped(to: extent) else { return nil }

        let mul1 = CIFilter.multiplyCompositing()
        mul1.inputImage = colorScore
        mul1.backgroundImage = lowTexture
        let mul2 = CIFilter.multiplyCompositing()
        mul2.inputImage = mul1.outputImage?.cropped(to: extent)
        mul2.backgroundImage = verticalPrior

        var combined = mul2.outputImage?.cropped(to: extent)
        if let subjectMask {
            let invSubject = CIFilter.colorInvert()
            invSubject.inputImage = fit(subjectMask, to: extent)
            if let bgOnly = invSubject.outputImage?.cropped(to: extent) {
                let mul3 = CIFilter.multiplyCompositing()
                mul3.inputImage = combined
                mul3.backgroundImage = bgOnly
                combined = mul3.outputImage?.cropped(to: extent)
            }
        }

        let contrastBoost = CIFilter.colorControls()
        contrastBoost.inputImage = combined
        contrastBoost.contrast = 2.2
        contrastBoost.saturation = 0
        let finalClamp = CIFilter.colorClamp()
        finalClamp.inputImage = contrastBoost.outputImage
        finalClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        finalClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        let soft = CIFilter.gaussianBlur()
        soft.inputImage = finalClamp.outputImage?.cropped(to: extent)
        soft.radius = 4.0
        return soft.outputImage?.cropped(to: extent)
    }

    private func maskCoverage(_ mask: CIImage, in extent: CGRect) -> Double {
        let areaAvg = CIFilter.areaAverage()
        areaAvg.inputImage = mask
        areaAvg.extent = extent
        guard let avgImg = areaAvg.outputImage else { return 0 }
        var bitmap = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            avgImg,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        return Double(bitmap[0]) / 255.0
    }

    private func refineMaskEdges(_ rawMask: CIImage, guideImage: CIImage, extent: CGRect) -> CIImage {
        if let guided = CIFilter(
            name: "CIGuidedFilter",
            parameters: [
                "inputImage": rawMask,
                "inputGuideImage": guideImage,
                "inputRadius": 8.0,
                "inputEpsilon": 0.001
            ]
        )?.outputImage {
            let clamped = CIFilter.colorClamp()
            clamped.inputImage = guided
            clamped.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
            clamped.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
            if let out = clamped.outputImage {
                return out.cropped(to: extent)
            }
        }
        let fallback = CIFilter.gaussianBlur()
        fallback.inputImage = rawMask
        fallback.radius = 2.0
        return (fallback.outputImage ?? rawMask).cropped(to: extent)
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

    // MARK: - Non-Destructive GPU Grade & Crop Pipeline

    /// Applies global basic grading, enabled AI local masks, optional red mask overlay, 90-degree rotation, and crop.
    public func applyGrade(
        _ grade: PhotoGradeSettings,
        to inputImage: CIImage,
        applyColorAdjustments: Bool = true,
        applyCrop: Bool = true,
        maskImages: [PhotoMaskKind: CIImage] = [:],
        overlayMask: CIImage? = nil
    ) -> CIImage {
        let base = normalizeOrigin(inputImage)
        let baseExtent = base.extent
        var image = base

        // 1. Global basic adjustments in unrotated source space
        if applyColorAdjustments {
            image = applyBasicAdjustments(
                exposure: grade.exposure,
                contrast: grade.contrast,
                highlights: grade.highlights,
                shadows: grade.shadows,
                temperature: grade.temperature,
                saturation: grade.saturation,
                to: image,
                extent: baseExtent
            )

            // 2. Local AI mask layers via CIBlendWithMask
            for layer in grade.masks where layer.isEnabled && !layer.adjustments.isDefault {
                guard let rawMask = maskImages[layer.kind] else { continue }
                var fittedMask = fit(rawMask, to: baseExtent)
                if layer.isInverted {
                    let invert = CIFilter.colorInvert()
                    invert.inputImage = fittedMask
                    if let inverted = invert.outputImage?.cropped(to: baseExtent) {
                        fittedMask = inverted
                    }
                }
                let local = applyBasicAdjustments(
                    exposure: layer.adjustments.exposure,
                    contrast: layer.adjustments.contrast,
                    highlights: layer.adjustments.highlights,
                    shadows: layer.adjustments.shadows,
                    temperature: layer.adjustments.temperature,
                    saturation: layer.adjustments.saturation,
                    to: image,
                    extent: baseExtent
                )
                let blend = CIFilter.blendWithMask()
                blend.inputImage = local
                blend.backgroundImage = image
                blend.maskImage = fittedMask
                if let blended = blend.outputImage {
                    image = blended.cropped(to: baseExtent)
                }
            }

            // 3. Optional 45% red mask selection overlay
            if let overlayMask {
                let fittedOverlay = fit(overlayMask, to: baseExtent)
                let redLayer = CIImage(color: CIColor(red: 1.0, green: 0.15, blue: 0.10, alpha: 1.0))
                    .cropped(to: baseExtent)
                let redBlend = CIFilter.blendWithMask()
                redBlend.inputImage = redLayer
                redBlend.backgroundImage = image
                redBlend.maskImage = fittedOverlay

                let opacityScale = CIFilter.colorMatrix()
                opacityScale.inputImage = fittedOverlay
                opacityScale.rVector = CIVector(x: 0.45, y: 0, z: 0, w: 0)
                opacityScale.gVector = CIVector(x: 0, y: 0.45, z: 0, w: 0)
                opacityScale.bVector = CIVector(x: 0, y: 0, z: 0.45, w: 0)
                opacityScale.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                opacityScale.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

                if let tinted = redBlend.outputImage, let scaledMask = opacityScale.outputImage {
                    let finalOverlay = CIFilter.blendWithMask()
                    finalOverlay.inputImage = tinted.cropped(to: baseExtent)
                    finalOverlay.backgroundImage = image
                    finalOverlay.maskImage = scaledMask.cropped(to: baseExtent)
                    if let out = finalOverlay.outputImage {
                        image = out.cropped(to: baseExtent)
                    }
                }
            }
        }

        image = image.cropped(to: baseExtent)

        // 4. Clockwise 90-degree rotation steps (CIImage uses Y-up coordinates, so CW visual = -90 deg)
        let turns = ((grade.rotationQuarterTurns % 4) + 4) % 4
        if turns > 0 {
            let angle = -CGFloat(turns) * (.pi / 2.0)
            image = normalizeOrigin(image.transformed(by: CGAffineTransform(rotationAngle: angle)))
        }

        let rotatedExtent = image.extent

        // 5. Normalized top-left crop mapped to CIImage bottom-left extent
        if applyCrop && grade.crop.isCropped {
            let w = rotatedExtent.width
            let h = rotatedExtent.height
            let cropRect = CGRect(
                x: rotatedExtent.minX + CGFloat(grade.crop.x) * w,
                y: rotatedExtent.minY + CGFloat(1.0 - grade.crop.y - grade.crop.height) * h,
                width: max(2.0, CGFloat(grade.crop.width) * w),
                height: max(2.0, CGFloat(grade.crop.height) * h)
            ).intersection(rotatedExtent)

            if !cropRect.isNull && cropRect.width >= 2 && cropRect.height >= 2 {
                image = normalizeOrigin(image.cropped(to: cropRect))
            }
        }

        return image
    }

    private func applyBasicAdjustments(
        exposure: Double,
        contrast: Double,
        highlights: Double,
        shadows: Double,
        temperature: Double,
        saturation: Double,
        to inputImage: CIImage,
        extent: CGRect
    ) -> CIImage {
        var image = inputImage

        if abs(exposure) > 0.001 {
            let exposureFilter = CIFilter.exposureAdjust()
            exposureFilter.inputImage = image
            exposureFilter.ev = Float(exposure)
            if let out = exposureFilter.outputImage {
                image = out
            }
        }

        if abs(temperature) > 0.001 {
            let tempFilter = CIFilter.temperatureAndTint()
            tempFilter.inputImage = image
            // Raising inputNeutral Kelvin tells CoreImage the source was cooler, shifting output warmer (+).
            let sourceKelvin = CGFloat(6500.0 + temperature * 28.0)
            tempFilter.neutral = CIVector(x: max(2200, min(12000, sourceKelvin)), y: 0)
            tempFilter.targetNeutral = CIVector(x: 6500, y: 0)
            if let out = tempFilter.outputImage {
                image = out
            }
        }

        if highlights < -0.001 || abs(shadows) > 0.001 {
            let hsFilter = CIFilter.highlightShadowAdjust()
            hsFilter.inputImage = image
            let highlightAmount: Float = highlights < 0
                ? Float(max(0.15, 1.0 + (highlights / 100.0) * 0.85))
                : 1.0
            let shadowAmount: Float = Float(shadows / 100.0)
            hsFilter.highlightAmount = highlightAmount
            hsFilter.shadowAmount = shadowAmount
            if let out = hsFilter.outputImage {
                image = out
            }
        }

        if highlights > 0.001 {
            let toneFilter = CIFilter.toneCurve()
            toneFilter.inputImage = image
            let boost = CGFloat(highlights / 100.0) * 0.14
            toneFilter.point0 = CGPoint(x: 0.0, y: 0.0)
            toneFilter.point1 = CGPoint(x: 0.25, y: 0.25)
            toneFilter.point2 = CGPoint(x: 0.50, y: 0.50 + boost * 0.25)
            toneFilter.point3 = CGPoint(x: 0.75, y: min(0.98, 0.75 + boost))
            toneFilter.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = toneFilter.outputImage {
                image = out
            }
        }

        if abs(contrast) > 0.001 || abs(saturation) > 0.001 {
            let colorFilter = CIFilter.colorControls()
            colorFilter.inputImage = image
            colorFilter.contrast = Float(max(0.25, 1.0 + (contrast / 100.0) * 0.45))
            colorFilter.saturation = Float(max(0.0, 1.0 + (saturation / 100.0) * 0.85))
            colorFilter.brightness = 0.0
            if let out = colorFilter.outputImage {
                image = out
            }
        }

        return image.cropped(to: extent)
    }

    public func renderPreviewCGImage(
        proxy: PhotoProxyPayload,
        grade: PhotoGradeSettings,
        showOriginal: Bool,
        applyCrop: Bool,
        maskImages: [PhotoMaskKind: CIImage] = [:],
        overlayMask: CIImage? = nil
    ) -> CGImage? {
        autoreleasepool {
            let ci = applyGrade(
                grade,
                to: proxy.proxyCIImage,
                applyColorAdjustments: !showOriginal,
                applyCrop: applyCrop,
                maskImages: maskImages,
                overlayMask: overlayMask
            )
            return ciContext.createCGImage(
                ci,
                from: ci.extent,
                format: .RGBA8,
                colorSpace: displayP3ColorSpace
            )
        }
    }

    // MARK: - Full-Resolution Export (EXIF Preserved + autoreleasepool)

    public func exportFullResolution(
        fromURL url: URL,
        grade: PhotoGradeSettings,
        format: PhotoExportFormat,
        outputURL: URL,
        maskImages: [PhotoMaskKind: CIImage] = [:]
    ) throws -> PhotoExportResult {
        try autoreleasepool {
            let ext = url.pathExtension
            let isRAW = PhotoSupportedFormats.isRAWExtension(ext)
            let originalProps = extractEXIFProperties(fromURL: url)

            let fullCI: CIImage
            let usedFallback: Bool
            if isRAW {
                let decoded = try decodeFullResolutionRAW(url: url)
                fullCI = decoded.image
                usedFallback = decoded.usedFallback
            } else {
                fullCI = try decodeFullResolutionStandard(url: url)
                usedFallback = false
            }

            return try writeFullResolutionImage(
                ciImage: fullCI,
                originalProperties: originalProps,
                grade: grade,
                format: format,
                outputURL: outputURL,
                usedPreviewFallback: usedFallback,
                maskImages: maskImages
            )
        }
    }

    public func exportFullResolution(
        fromData data: Data,
        filename: String,
        fileExtension: String,
        grade: PhotoGradeSettings,
        format: PhotoExportFormat,
        outputURL: URL,
        maskImages: [PhotoMaskKind: CIImage] = [:]
    ) throws -> PhotoExportResult {
        try autoreleasepool {
            let isRAW = PhotoSupportedFormats.isRAWExtension(fileExtension)
            let originalProps = extractEXIFProperties(fromData: data)

            let fullCI: CIImage
            let usedFallback: Bool
            if isRAW {
                let decoded = try decodeFullResolutionRAW(data: data, filename: filename, fileExtension: fileExtension)
                fullCI = decoded.image
                usedFallback = decoded.usedFallback
            } else {
                fullCI = try decodeFullResolutionStandard(data: data, filename: filename)
                usedFallback = false
            }

            return try writeFullResolutionImage(
                ciImage: fullCI,
                originalProperties: originalProps,
                grade: grade,
                format: format,
                outputURL: outputURL,
                usedPreviewFallback: usedFallback,
                maskImages: maskImages
            )
        }
    }

    // MARK: - Private Decode & Export Helpers

    private func decodeFullResolutionRAW(url: URL) throws -> (image: CIImage, usedFallback: Bool) {
        if let rawFilter = CIRAWFilter(imageURL: url) {
            rawFilter.scaleFactor = 1.0
            rawFilter.isDraftModeEnabled = false
            if let output = rawFilter.outputImage, output.extent.width > 0 {
                return (normalizeOrigin(output), false)
            }
            if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                return (normalizeOrigin(preview), true)
            }
        }
        if let fallback = decodeEmbeddedPreviewFallback(fromURL: url, maxLongEdge: nil) {
            return (fallback, true)
        }
        throw PhotoEngineError.unreadableImage(url.lastPathComponent)
    }

    private func decodeFullResolutionRAW(
        data: Data,
        filename: String,
        fileExtension: String
    ) throws -> (image: CIImage, usedFallback: Bool) {
        let hint = PhotoSupportedFormats.typeIdentifierHint(forFileExtension: fileExtension)
        if let rawFilter = CIRAWFilter(imageData: data, identifierHint: hint) {
            rawFilter.scaleFactor = 1.0
            rawFilter.isDraftModeEnabled = false
            if let output = rawFilter.outputImage, output.extent.width > 0 {
                return (normalizeOrigin(output), false)
            }
            if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                return (normalizeOrigin(preview), true)
            }
        }
        if let fallback = decodeEmbeddedPreviewFallback(fromData: data, maxLongEdge: nil) {
            return (fallback, true)
        }
        throw PhotoEngineError.unreadableImage(filename)
    }

    private func decodeFullResolutionStandard(url: URL) throws -> CIImage {
        if let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
           ci.extent.width > 0 {
            return normalizeOrigin(ci)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PhotoEngineError.unreadableImage(url.lastPathComponent)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return normalizeOrigin(CIImage(cgImage: cg).oriented(exifOrientation(from: props)))
    }

    private func decodeFullResolutionStandard(data: Data, filename: String) throws -> CIImage {
        if let ci = CIImage(data: data, options: [.applyOrientationProperty: true]),
           ci.extent.width > 0 {
            return normalizeOrigin(ci)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PhotoEngineError.unreadableImage(filename)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return normalizeOrigin(CIImage(cgImage: cg).oriented(exifOrientation(from: props)))
    }

    private func decodeEmbeddedPreviewFallback(fromURL url: URL, maxLongEdge: Int?) -> CIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decodeEmbeddedPreviewFallback(source: source, maxLongEdge: maxLongEdge)
    }

    private func decodeEmbeddedPreviewFallback(fromData data: Data, maxLongEdge: Int?) -> CIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decodeEmbeddedPreviewFallback(source: source, maxLongEdge: maxLongEdge)
    }

    private func decodeEmbeddedPreviewFallback(source: CGImageSource, maxLongEdge: Int?) -> CIImage? {
        if let maxLongEdge {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return normalizeOrigin(CIImage(cgImage: cg))
            }
        }
        if let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            return normalizeOrigin(CIImage(cgImage: cg).oriented(exifOrientation(from: props)))
        }
        return nil
    }

    private func writeFullResolutionImage(
        ciImage: CIImage,
        originalProperties: [CFString: Any],
        grade: PhotoGradeSettings,
        format: PhotoExportFormat,
        outputURL: URL,
        usedPreviewFallback: Bool,
        maskImages: [PhotoMaskKind: CIImage] = [:]
    ) throws -> PhotoExportResult {
        let graded = applyGrade(
            grade,
            to: ciImage,
            applyColorAdjustments: true,
            applyCrop: true,
            maskImages: maskImages
        )
        guard let cgImage = ciContext.createCGImage(
            graded,
            from: graded.extent,
            format: .RGBA8,
            colorSpace: displayP3ColorSpace
        ) else {
            throw PhotoEngineError.renderFailed
        }

        let utTypeIdentifier: CFString = (format == .heic)
            ? (UTType.heic.identifier as CFString)
            : (UTType.jpeg.identifier as CFString)

        try? FileManager.default.removeItem(at: outputURL)
        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, utTypeIdentifier, 1, nil) else {
            throw PhotoEngineError.destinationCreationFailed
        }

        var metadata = originalProperties
        // Baked pixels are already upright and cropped; enforce orientation = 1 to prevent double-rotation.
        metadata[kCGImagePropertyOrientation] = 1
        metadata[kCGImagePropertyPixelWidth] = cgImage.width
        metadata[kCGImagePropertyPixelHeight] = cgImage.height
        if var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        metadata[kCGImageDestinationLossyCompressionQuality] = (format == .heic) ? 0.92 : 0.95

        CGImageDestinationAddImage(destination, cgImage, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw PhotoEngineError.destinationCreationFailed
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return PhotoExportResult(
            outputURL: outputURL,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            fileSizeBytes: fileSize,
            usedPreviewFallback: usedPreviewFallback
        )
    }

    private func extractEXIFProperties(fromURL url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }
        return sanitizedMetadata(props)
    }

    private func extractEXIFProperties(fromData data: Data) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }
        return sanitizedMetadata(props)
    }

    private func sanitizedMetadata(_ props: [CFString: Any]) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        let preservedKeys: [CFString] = [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary
        ]
        for key in preservedKeys {
            if let value = props[key] {
                result[key] = value
            }
        }
        return result
    }

    private func normalizeOrigin(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isNull, !extent.isInfinite else { return image }
        if abs(extent.origin.x) < 0.001 && abs(extent.origin.y) < 0.001 {
            return image
        }
        return image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
    }

    private func downscaleIfNeeded(_ image: CIImage, maxLongEdge: CGFloat) -> CIImage {
        let longEdge = max(image.extent.width, image.extent.height)
        guard longEdge > maxLongEdge, longEdge > 0 else { return image }
        let scale = maxLongEdge / longEdge
        return normalizeOrigin(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
    }

    private func exifOrientation(from props: [CFString: Any]?) -> CGImagePropertyOrientation {
        if let raw = props?[kCGImagePropertyOrientation] as? UInt32,
           let orientation = CGImagePropertyOrientation(rawValue: raw) {
            return orientation
        }
        return .up
    }

    private func orientedDimensions(from props: [CFString: Any]?) -> (width: Int, height: Int)? {
        guard let props,
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        let orientation = exifOrientation(from: props)
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return (h, w)
        default:
            return (w, h)
        }
    }

    private func makeSpecBadge(formatBadge: String, width: Int, height: Int, suffix: String?) -> String {
        let mp = Double(width * height) / 1_000_000.0
        let mpPart = mp >= 1.0 ? String(format: "%.0fMP", mp.rounded()) : "\(width)×\(height)"
        if let suffix {
            return "\(formatBadge) · \(mpPart) · \(suffix)"
        }
        return "\(formatBadge) · \(mpPart)"
    }
}
