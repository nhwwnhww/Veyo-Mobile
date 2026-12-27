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
    public let lensMetadata: PhotoLensMetadata

    public init(
        proxyCIImage: CIImage,
        sourceWidth: Int,
        sourceHeight: Int,
        decodeMode: PhotoDecodeMode,
        formatBadge: String,
        specBadge: String,
        lensMetadata: PhotoLensMetadata = .empty
    ) {
        self.proxyCIImage = proxyCIImage
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.decodeMode = decodeMode
        self.formatBadge = formatBadge
        self.specBadge = specBadge
        self.lensMetadata = lensMetadata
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
    private let analysisCIContext: CIContext
    private let exportCIContexts: [CIContext]
    private let exportContextLock = NSLock()
    private var nextExportContextIndex: Int = 0
    private let workingColorSpace: CGColorSpace
    private let displayP3ColorSpace: CGColorSpace
    private let srgbColorSpace: CGColorSpace

    /// Optional CoreML segmentation model override for `.sky` masks; when nil, uses CoreImage sky heuristic.
    public var skySegmentationModel: VNCoreMLModel?

    private let maskCache: NSCache<NSString, MaskBox> = {
        let cache = NSCache<NSString, MaskBox>()
        cache.countLimit = 12
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private let colorLUTProcessor = PhotoColorLUTProcessor()
    private let maskBrushProcessor = PhotoMaskBrushProcessor()
    private let autoEnhancer = PhotoAutoEnhancer()
    private let portraitAnalyzer = PhotoPortraitAnalyzer()
    private let lensCorrectionProcessor = PhotoLensCorrectionProcessor()
    private let liquifyProcessor = PhotoLiquifyProcessor()
    private let aiDenoiseProcessor = PhotoAIDenoiseProcessor()
    private let clippingOverlayProcessor = PhotoClippingOverlayProcessor()
    private let whiteBalanceSolver = PhotoWhiteBalanceSolver()

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device else {
            fatalError("Metal device unavailable on this iOS device.")
        }
        let workingCS = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.linearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let p3CS = CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        let srgbCS = CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        self.metalDevice = device
        self.workingColorSpace = workingCS
        self.displayP3ColorSpace = p3CS
        self.srgbColorSpace = srgbCS
        // Disable unbounded intermediate caching on iOS unified memory so long RAW editing sessions stay flat.
        self.ciContext = CIContext(
            mtlDevice: device,
            options: [
                .workingColorSpace: workingCS,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: false,
                .name: "VeyoPhotoEngine"
            ]
        )
        self.analysisCIContext = CIContext(
            mtlDevice: device,
            options: [
                .workingColorSpace: workingCS,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: false,
                .name: "VeyoPhotoEngine.Analysis"
            ]
        )
        // Dedicated 2-slot export context pool avoids lock contention across concurrent batch RAW workers.
        self.exportCIContexts = (0..<2).map { idx in
            CIContext(
                mtlDevice: device,
                options: [
                    .workingColorSpace: workingCS,
                    .workingFormat: CIFormat.RGBAh,
                    .cacheIntermediates: false,
                    .name: "VeyoPhotoEngine.Export.\(idx)"
                ]
            )
        }
    }

    private func acquireExportContext() -> CIContext {
        exportContextLock.lock()
        let idx = nextExportContextIndex % exportCIContexts.count
        nextExportContextIndex &+= 1
        exportContextLock.unlock()
        return exportCIContexts[idx]
    }

    /// Flushes CoreImage/Metal intermediate caches and transient brush masks to keep unified memory flat.
    public func clearTransientCaches() {
        ciContext.clearCaches()
        analysisCIContext.clearCaches()
        for ctx in exportCIContexts {
            ctx.clearCaches()
        }
        maskBrushProcessor.removeAll()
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
        return autoreleasepool {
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
                    return analysisCIContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: displayP3ColorSpace)
                }
            }
            return nil
        }
    }

    public func generateThumbnail(from data: Data, fileExtension: String, maxPixelSize: Int = 360) -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        return autoreleasepool {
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
                    return analysisCIContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: displayP3ColorSpace)
                }
            }
            return nil
        }
    }

    // MARK: - Proxy Decode (~2048px GPU Cache)

    public func decodeProxy(from url: URL, maxLongEdge: CGFloat = 2048) throws -> PhotoProxyPayload {
        let filename = url.lastPathComponent
        let ext = url.pathExtension
        let formatBadge = PhotoSupportedFormats.formatBadge(forFileExtension: ext)
        let isRAW = PhotoSupportedFormats.isRAWExtension(ext)
        let rawProps = extractRawProperties(fromURL: url)

        if isRAW {
            if let rawFilter = CIRAWFilter(imageURL: url) {
                let nativeW = Int(rawFilter.nativeSize.width.rounded())
                let nativeH = Int(rawFilter.nativeSize.height.rounded())
                let maxNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                if maxNative > 0 {
                    rawFilter.scaleFactor = Float(min(1.0, maxLongEdge / maxNative))
                }
                let hasEmbeddedLens = rawFilter.isLensCorrectionSupported
                if hasEmbeddedLens {
                    rawFilter.isLensCorrectionEnabled = true
                }
                rawFilter.isDraftModeEnabled = false
                if let output = rawFilter.outputImage, output.extent.width > 0, output.extent.height > 0 {
                    let oriented = materializeRAWProxy(output)
                    let sourceW = max(nativeW, Int(oriented.extent.width.rounded()))
                    let sourceH = max(nativeH, Int(oriented.extent.height.rounded()))
                    let spec = makeSpecBadge(formatBadge: formatBadge, width: sourceW, height: sourceH, suffix: "RAW")
                    let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: hasEmbeddedLens)
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: sourceW,
                        sourceHeight: sourceH,
                        decodeMode: .rawFull,
                        formatBadge: formatBadge,
                        specBadge: spec,
                        lensMetadata: lensMeta
                    )
                } else if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                    let oriented = normalizeOrigin(preview)
                    let w = max(nativeW, Int(oriented.extent.width.rounded()))
                    let h = max(nativeH, Int(oriented.extent.height.rounded()))
                    let spec = makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽")
                    let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: false)
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: w,
                        sourceHeight: h,
                        decodeMode: .embeddedPreviewFallback,
                        formatBadge: formatBadge,
                        specBadge: spec,
                        lensMetadata: lensMeta
                    )
                }
            }
            if let fallback = decodeEmbeddedPreviewFallback(fromURL: url, maxLongEdge: Int(maxLongEdge)) {
                let w = Int(fallback.extent.width.rounded())
                let h = Int(fallback.extent.height.rounded())
                let spec = makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽")
                let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: false)
                return PhotoProxyPayload(
                    proxyCIImage: fallback,
                    sourceWidth: w,
                    sourceHeight: h,
                    decodeMode: .embeddedPreviewFallback,
                    formatBadge: formatBadge,
                    specBadge: spec,
                    lensMetadata: lensMeta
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
        let lensMeta = extractLensMetadata(from: props ?? rawProps, hasEmbeddedRAWLensCorrection: false)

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
                specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: nil),
                lensMetadata: lensMeta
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
                specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: nil),
                lensMetadata: lensMeta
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
        let rawProps = extractRawProperties(fromData: data)

        if isRAW {
            let hint = PhotoSupportedFormats.typeIdentifierHint(forFileExtension: fileExtension)
            if let rawFilter = CIRAWFilter(imageData: data, identifierHint: hint) {
                let nativeW = Int(rawFilter.nativeSize.width.rounded())
                let nativeH = Int(rawFilter.nativeSize.height.rounded())
                let maxNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                if maxNative > 0 {
                    rawFilter.scaleFactor = Float(min(1.0, maxLongEdge / maxNative))
                }
                let hasEmbeddedLens = rawFilter.isLensCorrectionSupported
                if hasEmbeddedLens {
                    rawFilter.isLensCorrectionEnabled = true
                }
                rawFilter.isDraftModeEnabled = false
                if let output = rawFilter.outputImage, output.extent.width > 0, output.extent.height > 0 {
                    let oriented = materializeRAWProxy(output)
                    let sourceW = max(nativeW, Int(oriented.extent.width.rounded()))
                    let sourceH = max(nativeH, Int(oriented.extent.height.rounded()))
                    let spec = makeSpecBadge(formatBadge: formatBadge, width: sourceW, height: sourceH, suffix: "RAW")
                    let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: hasEmbeddedLens)
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: sourceW,
                        sourceHeight: sourceH,
                        decodeMode: .rawFull,
                        formatBadge: formatBadge,
                        specBadge: spec,
                        lensMetadata: lensMeta
                    )
                } else if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                    let oriented = normalizeOrigin(preview)
                    let w = max(nativeW, Int(oriented.extent.width.rounded()))
                    let h = max(nativeH, Int(oriented.extent.height.rounded()))
                    let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: false)
                    return PhotoProxyPayload(
                        proxyCIImage: oriented,
                        sourceWidth: w,
                        sourceHeight: h,
                        decodeMode: .embeddedPreviewFallback,
                        formatBadge: formatBadge,
                        specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽"),
                        lensMetadata: lensMeta
                    )
                }
            }
            if let fallback = decodeEmbeddedPreviewFallback(fromData: data, maxLongEdge: Int(maxLongEdge)) {
                let w = Int(fallback.extent.width.rounded())
                let h = Int(fallback.extent.height.rounded())
                let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: false)
                return PhotoProxyPayload(
                    proxyCIImage: fallback,
                    sourceWidth: w,
                    sourceHeight: h,
                    decodeMode: .embeddedPreviewFallback,
                    formatBadge: formatBadge,
                    specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: "預覽"),
                    lensMetadata: lensMeta
                )
            }
            throw PhotoEngineError.unreadableImage(filename)
        }

        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw PhotoEngineError.unreadableImage(filename)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let nativeDims = orientedDimensions(from: props)
        let lensMeta = extractLensMetadata(from: props ?? rawProps, hasEmbeddedRAWLensCorrection: false)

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
                specBadge: makeSpecBadge(formatBadge: formatBadge, width: w, height: h, suffix: nil),
                lensMetadata: lensMeta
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
        maskBrushProcessor.removeAll()
    }

    public func clearBrushMaskCache() {
        maskBrushProcessor.removeAll()
    }

    public func sampleSeedRGB(at normalizedPoint: MaskNormalizedPoint, in proxy: PhotoProxyPayload) -> [Float] {
        autoreleasepool {
            maskBrushProcessor.sampleSeedRGB(
                at: normalizedPoint,
                in: normalizeOrigin(proxy.proxyCIImage),
                ciContext: ciContext
            )
        }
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

        case .background, .brush:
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

    // MARK: - Histogram & Non-Destructive GPU Grade & Crop Pipeline

    public func computeHistogram(for proxy: PhotoProxyPayload, bins: Int = 64) -> [Float] {
        autoreleasepool {
            colorLUTProcessor.computeLuminanceHistogram(
                from: normalizeOrigin(proxy.proxyCIImage),
                ciContext: analysisCIContext,
                bins: bins
            )
        }
    }

    public func computeRGBHistogram(from cgImage: CGImage, bins: Int = 64) -> PhotoRGBHistogram {
        autoreleasepool {
            let ci = normalizeOrigin(CIImage(cgImage: cgImage))
            return colorLUTProcessor.computeRGBHistogram(from: ci, ciContext: analysisCIContext, bins: bins)
        }
    }

    public func computeAutoEnhanceRecipe(for proxy: PhotoProxyPayload) -> PhotoPresetRecipe {
        autoreleasepool {
            autoEnhancer.computeRecipe(
                from: normalizeOrigin(proxy.proxyCIImage),
                ciContext: analysisCIContext
            )
        }
    }

    /// Estimates photo luminance/chroma noise levels on-device and returns recommended AI Denoise parameters.
    public func estimateNoise(for proxy: PhotoProxyPayload) -> PhotoNoiseAnalysis {
        autoreleasepool {
            aiDenoiseProcessor.estimateNoise(
                in: normalizeOrigin(proxy.proxyCIImage),
                ciContext: analysisCIContext,
                isNativeRAW: proxy.decodeMode == .rawFull
            )
        }
    }

    public func analyzeAndRecommendAutoStyles(
        for proxy: PhotoProxyPayload,
        hasPortrait: Bool = false,
        hasSky: Bool = false,
        includePortraitDetection: Bool = true
    ) -> AutoEnhanceSessionResult {
        autoreleasepool {
            let normalized = normalizeOrigin(proxy.proxyCIImage)
            let detectedPortrait = includePortraitDetection
                ? portraitAnalyzer.analyze(ciImage: normalized, ciContext: analysisCIContext)
                : .none
            let effectivePortrait: PortraitContext
            if detectedPortrait.hasPortrait {
                effectivePortrait = detectedPortrait
            } else if hasPortrait {
                effectivePortrait = PortraitContext(
                    hasPortrait: true,
                    faceCount: 0,
                    framing: .environmental,
                    faceMeanLuma: nil,
                    faceWarmth: nil
                )
            } else {
                effectivePortrait = .none
            }
            return autoEnhancer.analyzeAndRecommend(
                from: normalized,
                ciContext: analysisCIContext,
                hasPortrait: effectivePortrait.hasPortrait,
                portraitContext: effectivePortrait,
                hasSky: hasSky
            )
        }
    }

    public func recomputeRecommendations(
        from analysis: PhotoAnalysisProfile,
        override: AutoEnhanceSceneOverride,
        maxRecommendations: Int = 4
    ) -> AutoEnhanceSessionResult {
        autoEnhancer.recomputeRecommendations(
            from: analysis,
            override: override,
            maxRecommendations: maxRecommendations
        )
    }

    public func makePresetPreviewBase(from proxy: PhotoProxyPayload, maxLongEdge: CGFloat = 140) -> CIImage {
        autoreleasepool {
            let scaled = downscaleIfNeeded(normalizeOrigin(proxy.proxyCIImage), maxLongEdge: maxLongEdge)
            let extent = scaled.extent
            if !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2,
               let baked = analysisCIContext.createCGImage(
                   scaled,
                   from: extent,
                   format: .RGBAh,
                   colorSpace: workingColorSpace
               ) {
                return normalizeOrigin(CIImage(cgImage: baked))
            }
            return scaled
        }
    }

    public func renderPresetThumbnailCGImage(baseCI: CIImage, grade: PhotoGradeSettings) -> CGImage? {
        autoreleasepool {
            let ci = applyGrade(
                grade,
                to: baseCI,
                applyColorAdjustments: true,
                applyCrop: true,
                maskImages: [:],
                overlayMaskLayerID: nil,
                visualizeRangeSwatchID: nil,
                isPreview: true,
                refineSmartBrushEdges: false
            )
            return analysisCIContext.createCGImage(
                ci,
                from: ci.extent,
                format: .RGBA8,
                colorSpace: displayP3ColorSpace
            )
        }
    }

    /// Applies global basic grading, Tone Curve, 8-color HSL Mixer, Point Color, enabled AI/brush local masks,
    /// optional red mask overlay, 90-degree rotation, and crop.
    public func applyGrade(
        _ grade: PhotoGradeSettings,
        to inputImage: CIImage,
        applyColorAdjustments: Bool = true,
        applyCrop: Bool = true,
        maskImages: [PhotoMaskKind: CIImage] = [:],
        overlayMaskLayerID: UUID? = nil,
        visualizeRangeSwatchID: UUID? = nil,
        isPreview: Bool = false,
        refineSmartBrushEdges: Bool = true,
        lensMetadata: PhotoLensMetadata = .empty
    ) -> CIImage {
        let base = normalizeOrigin(inputImage)
        let baseExtent = base.extent
        var image = base

        // 1. Optical Lens Correction + Photo AI Denoise + Global basic adjustments + Tone Curve + HSL + Point Color
        if applyColorAdjustments {
            if !grade.lensCorrection.isDefault {
                image = lensCorrectionProcessor.apply(
                    to: image,
                    settings: grade.lensCorrection,
                    metadata: lensMetadata
                )
            }
            if grade.aiDenoise.hasActiveEffect {
                let subjectHint = maskImages[.subject].map { fit($0, to: baseExtent) }
                image = aiDenoiseProcessor.apply(
                    to: image,
                    settings: grade.aiDenoise,
                    ciContext: ciContext,
                    subjectMask: subjectHint,
                    isPreview: isPreview
                )
            }
            image = applyColorPipeline(
                basic: BasicAdjustments(grade: grade),
                toneCurve: grade.toneCurve,
                colorMixer: grade.colorMixer,
                pointColor: grade.pointColor,
                visualizeRangeSwatchID: visualizeRangeSwatchID,
                to: image,
                extent: baseExtent,
                isPreview: isPreview
            )

            var computedMasksByLayerID: [UUID: CIImage] = [:]

            func resolvedMask(for layer: PhotoMaskLayer) -> CIImage? {
                if let cached = computedMasksByLayerID[layer.id] {
                    return cached
                }
                let baseAI = maskImages[layer.kind]
                let rawEffective: CIImage?
                if !layer.strokes.isEmpty || layer.kind == .brush {
                    rawEffective = maskBrushProcessor.compositeLayerMask(
                        layer: layer,
                        baseAIMask: baseAI,
                        sourceCI: base,
                        ciContext: ciContext,
                        targetExtent: baseExtent,
                        isPreview: isPreview,
                        refineSmartEdges: refineSmartBrushEdges
                    )
                } else if let baseAI {
                    rawEffective = fit(baseAI, to: baseExtent)
                } else {
                    rawEffective = nil
                }

                guard var mask = rawEffective else { return nil }
                if layer.isInverted {
                    let invert = CIFilter.colorInvert()
                    invert.inputImage = mask
                    if let inverted = invert.outputImage?.cropped(to: baseExtent) {
                        mask = inverted
                    }
                }
                computedMasksByLayerID[layer.id] = mask
                return mask
            }

            // 2. Local AI + manual brush mask layers using the exact same color pipeline via CIBlendWithMask
            var didVisualizeMaskRange = false
            for layer in grade.masks {
                let isVisualizingThisMask = (visualizeRangeSwatchID != nil) &&
                    layer.adjustments.pointColor.swatches.contains { $0.id == visualizeRangeSwatchID }
                guard (layer.isEnabled && !layer.adjustments.isDefault) || isVisualizingThisMask else { continue }
                guard let effectiveMask = resolvedMask(for: layer) else { continue }

                let adj = layer.adjustments
                let local = applyColorPipeline(
                    basic: BasicAdjustments(mask: adj),
                    toneCurve: adj.toneCurve,
                    colorMixer: adj.colorMixer,
                    pointColor: adj.pointColor,
                    visualizeRangeSwatchID: isVisualizingThisMask ? visualizeRangeSwatchID : nil,
                    to: image,
                    extent: baseExtent,
                    isPreview: isPreview
                )

                let background: CIImage
                if isVisualizingThisMask {
                    let grayBG = CIFilter.colorControls()
                    grayBG.inputImage = image
                    grayBG.saturation = 0.0
                    background = grayBG.outputImage?.cropped(to: baseExtent) ?? image
                } else {
                    background = image
                }

                let blend = CIFilter.blendWithMask()
                blend.inputImage = local
                blend.backgroundImage = background
                blend.maskImage = effectiveMask
                if let blended = blend.outputImage {
                    image = blended.cropped(to: baseExtent)
                }

                if isVisualizingThisMask {
                    didVisualizeMaskRange = true
                    break
                }
            }

            // 2b. Atmosphere effects (Monochrome + Black-Mist Bloom + Film Grain)
            if !didVisualizeMaskRange && visualizeRangeSwatchID == nil {
                let monochromeMix = grade.activePresetID != nil ? grade.presetIntensity : 1.0
                image = applyAtmosphereEffects(
                    bloom: grade.bloom,
                    grain: grade.grain,
                    isMonochrome: grade.isMonochrome,
                    monochromeMix: monochromeMix,
                    to: image,
                    extent: baseExtent
                )
            }

            // 3. Optional 45% red mask selection overlay
            if !didVisualizeMaskRange,
               let overlayMaskLayerID,
               let overlayLayer = grade.masks.first(where: { $0.id == overlayMaskLayerID }),
               let fittedOverlay = resolvedMask(for: overlayLayer) {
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

        // 6. Non-destructive GPU Liquify (operates in final display space so preview & full-res export match 1:1)
        if applyColorAdjustments && !grade.liquify.isDefault {
            image = normalizeOrigin(liquifyProcessor.apply(to: image, settings: grade.liquify))
        }

        return image
    }

    private struct BasicAdjustments {
        let exposure: Double
        let contrast: Double
        let highlights: Double
        let shadows: Double
        let whites: Double
        let blacks: Double
        let temperature: Double
        let tint: Double
        let texture: Double
        let clarity: Double
        let dehaze: Double
        let vibrance: Double
        let saturation: Double

        init(grade: PhotoGradeSettings) {
            self.exposure = grade.exposure
            self.contrast = grade.contrast
            self.highlights = grade.highlights
            self.shadows = grade.shadows
            self.whites = grade.whites
            self.blacks = grade.blacks
            self.temperature = grade.temperature
            self.tint = grade.tint
            self.texture = grade.texture
            self.clarity = grade.clarity
            self.dehaze = grade.dehaze
            self.vibrance = grade.vibrance
            self.saturation = grade.saturation
        }

        init(mask: PhotoMaskAdjustments) {
            self.exposure = mask.exposure
            self.contrast = mask.contrast
            self.highlights = mask.highlights
            self.shadows = mask.shadows
            self.whites = mask.whites
            self.blacks = mask.blacks
            self.temperature = mask.temperature
            self.tint = mask.tint
            self.texture = mask.texture
            self.clarity = mask.clarity
            self.dehaze = mask.dehaze
            self.vibrance = mask.vibrance
            self.saturation = mask.saturation
        }
    }

    private func applyColorPipeline(
        basic: BasicAdjustments,
        toneCurve: ToneCurveSettings,
        colorMixer: PhotoColorMixerSettings,
        pointColor: PhotoPointColorSettings,
        visualizeRangeSwatchID: UUID?,
        to inputImage: CIImage,
        extent: CGRect,
        isPreview: Bool
    ) -> CIImage {
        var image = applyBasicAdjustments(
            basic,
            to: inputImage,
            extent: extent
        )
        image = colorLUTProcessor.apply(
            to: image,
            toneCurve: toneCurve,
            colorMixer: colorMixer,
            pointColor: pointColor,
            visualizeRangeSwatchID: visualizeRangeSwatchID,
            displayP3ColorSpace: displayP3ColorSpace,
            isPreview: isPreview
        )
        return image.cropped(to: extent)
    }

    private func applyAtmosphereEffects(
        bloom: Double,
        grain: Double,
        isMonochrome: Bool,
        monochromeMix: Double,
        to inputImage: CIImage,
        extent: CGRect
    ) -> CIImage {
        let clampedBloom = min(max(bloom, 0.0), 100.0)
        let clampedGrain = min(max(grain, 0.0), 100.0)
        let monoStrength = isMonochrome ? min(max(monochromeMix, 0.0), 1.0) : 0.0

        // Zero-overhead fast-path when all atmosphere controls are inactive.
        guard clampedBloom > 0.001 || clampedGrain > 0.001 || monoStrength > 0.001 else {
            return inputImage
        }

        var image = inputImage

        // 1. Monochrome conversion before bloom & grain so halation and film grain remain B&W.
        if monoStrength > 0.001 {
            let monoFilter = CIFilter.colorControls()
            monoFilter.inputImage = image
            monoFilter.saturation = Float(max(0.0, 1.0 - monoStrength))
            if let out = monoFilter.outputImage {
                image = out.cropped(to: extent)
            }
        }

        // 2. Highlight bloom / Black-Mist halation (highlights > 0.80 only, leaving shadows/midtones crisp).
        if clampedBloom > 0.001 {
            let norm = clampedBloom / 100.0
            let longEdge = max(extent.width, extent.height)
            let radius = Float(max(2.0, longEdge * (0.010 + 0.014 * norm)))

            let sourceClamp = CIFilter.colorClamp()
            sourceClamp.inputImage = image
            sourceClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
            sourceClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

            if let clampedSource = sourceClamp.outputImage?.cropped(to: extent) {
                let toPerceptual = CIFilter.linearToSRGBToneCurve()
                toPerceptual.inputImage = clampedSource

                // Remap perceptual luminance [0.80, 1.00] -> [0.0, 1.0]; zero out shadows/midtones.
                let invRange: CGFloat = 5.0
                let lumaVec = CIVector(x: 0.2126 * invRange, y: 0.7152 * invRange, z: 0.0722 * invRange, w: 0)
                let lumaRemap = CIFilter.colorMatrix()
                lumaRemap.inputImage = toPerceptual.outputImage
                lumaRemap.rVector = lumaVec
                lumaRemap.gVector = lumaVec
                lumaRemap.bVector = lumaVec
                lumaRemap.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                lumaRemap.biasVector = CIVector(x: -4.0, y: -4.0, z: -4.0, w: 0)

                let maskClamp = CIFilter.colorClamp()
                maskClamp.inputImage = lumaRemap.outputImage
                maskClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
                maskClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

                let smoothRollOff = CIFilter.gammaAdjust()
                smoothRollOff.inputImage = maskClamp.outputImage
                smoothRollOff.power = 1.5

                if let highlightMask = smoothRollOff.outputImage?.cropped(to: extent) {
                    let isolateHighlights = CIFilter.multiplyCompositing()
                    isolateHighlights.inputImage = clampedSource
                    isolateHighlights.backgroundImage = highlightMask

                    if let isolatedHighlights = isolateHighlights.outputImage?.cropped(to: extent) {
                        let blurHighlights = CIFilter.gaussianBlur()
                        blurHighlights.inputImage = isolatedHighlights.clampedToExtent()
                        blurHighlights.radius = radius

                        if let blurredHighlights = blurHighlights.outputImage?.cropped(to: extent) {
                            let glowStrength = CGFloat(norm * 0.32)
                            let scaleGlow = CIFilter.colorMatrix()
                            scaleGlow.inputImage = blurredHighlights
                            scaleGlow.rVector = CIVector(x: glowStrength, y: 0, z: 0, w: 0)
                            scaleGlow.gVector = CIVector(x: 0, y: glowStrength, z: 0, w: 0)
                            scaleGlow.bVector = CIVector(x: 0, y: 0, z: glowStrength, w: 0)
                            scaleGlow.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                            scaleGlow.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

                            if let glowLayer = scaleGlow.outputImage?.cropped(to: extent) {
                                let screenBlend = CIFilter.screenBlendMode()
                                screenBlend.inputImage = glowLayer
                                screenBlend.backgroundImage = clampedSource
                                if let out = screenBlend.outputImage {
                                    image = out.cropped(to: extent)
                                }
                            }
                        }
                    }
                }
            }
        }

        // 3. Fine monochrome film grain scaled consistently between proxy preview and full-res export.
        if clampedGrain > 0.001,
           let noiseRaw = CIFilter.randomGenerator().outputImage {
            let norm = clampedGrain / 100.0
            let strength = CGFloat(norm * 0.16)
            let bias = 0.5 * (1.0 - strength)

            let monoNoise = CIFilter.colorMatrix()
            monoNoise.inputImage = noiseRaw
            let lumVec = CIVector(x: 0.2126 * strength, y: 0.7152 * strength, z: 0.0722 * strength, w: 0)
            monoNoise.rVector = lumVec
            monoNoise.gVector = lumVec
            monoNoise.bVector = lumVec
            monoNoise.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            monoNoise.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

            if var grainLayer = monoNoise.outputImage {
                let grainScale = max(1.0, max(extent.width, extent.height) / 1800.0)
                if grainScale > 1.001 {
                    grainLayer = grainLayer.transformed(by: CGAffineTransform(scaleX: grainScale, y: grainScale))
                }
                let softLight = CIFilter.softLightBlendMode()
                softLight.inputImage = grainLayer.cropped(to: extent)
                softLight.backgroundImage = image
                if let out = softLight.outputImage {
                    image = out.cropped(to: extent)
                }
            }
        }

        return image.cropped(to: extent)
    }

    private func applyBasicAdjustments(
        _ basic: BasicAdjustments,
        to inputImage: CIImage,
        extent: CGRect
    ) -> CIImage {
        var image = inputImage
        let longEdge = max(extent.width, extent.height)

        // 1. Exposure (曝光度)
        if abs(basic.exposure) > 0.001 {
            let exposureFilter = CIFilter.exposureAdjust()
            exposureFilter.inputImage = image
            exposureFilter.ev = Float(basic.exposure)
            if let out = exposureFilter.outputImage {
                image = out
            }
        }

        // 2. White Balance: Temperature & Tint (色温 / 色调)
        if abs(basic.temperature) > 0.001 || abs(basic.tint) > 0.001 {
            let tempFilter = CIFilter.temperatureAndTint()
            tempFilter.inputImage = image
            // Raising inputNeutral Kelvin tells CoreImage the source was cooler, shifting output warmer (+).
            // Negative inputNeutral tint tells CoreImage the source was greener, shifting output magenta (+tint).
            let sourceKelvin = CGFloat(6500.0 + basic.temperature * 28.0)
            let sourceTint = CGFloat(-basic.tint * 0.9)
            tempFilter.neutral = CIVector(x: max(2200, min(12000, sourceKelvin)), y: sourceTint)
            tempFilter.targetNeutral = CIVector(x: 6500, y: 0)
            if let out = tempFilter.outputImage {
                image = out
            }
        }

        // 3. Highlights & Shadows (高光 / 阴影)
        if basic.highlights < -0.001 || abs(basic.shadows) > 0.001 {
            let hsFilter = CIFilter.highlightShadowAdjust()
            hsFilter.inputImage = image
            let highlightAmount: Float = basic.highlights < 0
                ? Float(max(0.15, 1.0 + (basic.highlights / 100.0) * 0.85))
                : 1.0
            let shadowAmount: Float = Float(basic.shadows / 100.0)
            hsFilter.highlightAmount = highlightAmount
            hsFilter.shadowAmount = shadowAmount
            if let out = hsFilter.outputImage {
                image = out
            }
        }

        if basic.highlights > 0.001 {
            let toneFilter = CIFilter.toneCurve()
            toneFilter.inputImage = image
            let boost = CGFloat(basic.highlights / 100.0) * 0.14
            toneFilter.point0 = CGPoint(x: 0.0, y: 0.0)
            toneFilter.point1 = CGPoint(x: 0.25, y: 0.25)
            toneFilter.point2 = CGPoint(x: 0.50, y: 0.50 + boost * 0.25)
            toneFilter.point3 = CGPoint(x: 0.75, y: min(0.98, 0.75 + boost))
            toneFilter.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = toneFilter.outputImage {
                image = out
            }
        }

        // 4. Whites & Blacks (白色色阶 / 黑色色阶)
        if abs(basic.whites) > 0.001 || abs(basic.blacks) > 0.001 {
            let w = CGFloat(basic.whites / 100.0)
            let b = CGFloat(basic.blacks / 100.0)
            let p0X = b < 0 ? min(0.08, -b * 0.07) : 0.0
            let p0Y = b > 0 ? min(0.09, b * 0.085) : 0.0
            let p1Y = min(0.42, max(0.06, 0.25 + b * 0.075))
            let p3Y = min(0.95, max(0.58, 0.75 + w * 0.095))
            let p4X = w > 0 ? max(0.90, 1.0 - w * 0.085) : 1.0
            let p4Y = w < 0 ? max(0.86, 1.0 + w * 0.12) : 1.0

            let wbCurve = CIFilter.toneCurve()
            wbCurve.inputImage = image
            wbCurve.point0 = CGPoint(x: p0X, y: p0Y)
            wbCurve.point1 = CGPoint(x: 0.25, y: p1Y)
            wbCurve.point2 = CGPoint(x: 0.50, y: 0.50)
            wbCurve.point3 = CGPoint(x: 0.75, y: p3Y)
            wbCurve.point4 = CGPoint(x: p4X, y: p4Y)
            if let out = wbCurve.outputImage {
                image = out
            }
        }

        // 5. Dehaze (去朦胧)
        if abs(basic.dehaze) > 0.001 {
            let d = CGFloat(basic.dehaze / 100.0)
            if d > 0 {
                let hazeCurve = CIFilter.toneCurve()
                hazeCurve.inputImage = image
                hazeCurve.point0 = CGPoint(x: min(0.09, d * 0.075), y: 0.0)
                hazeCurve.point1 = CGPoint(x: 0.25, y: max(0.10, 0.25 - d * 0.07))
                hazeCurve.point2 = CGPoint(x: 0.50, y: 0.50 - d * 0.02)
                hazeCurve.point3 = CGPoint(x: 0.75, y: min(0.86, 0.75 + d * 0.045))
                hazeCurve.point4 = CGPoint(x: 1.0, y: 1.0)
                if let out = hazeCurve.outputImage {
                    image = out
                }
                let localContrast = CIFilter.unsharpMask()
                localContrast.inputImage = image.clampedToExtent()
                localContrast.radius = Float(max(10.0, longEdge * 0.022))
                localContrast.intensity = Float(d * 0.28)
                if let out = localContrast.outputImage {
                    image = out.cropped(to: extent)
                }
                let dehazeVib = CIFilter.vibrance()
                dehazeVib.inputImage = image
                dehazeVib.amount = Float(d * 0.30)
                if let out = dehazeVib.outputImage {
                    image = out
                }
            } else {
                let mist = -d
                let hazeCurve = CIFilter.toneCurve()
                hazeCurve.inputImage = image
                hazeCurve.point0 = CGPoint(x: 0.0, y: min(0.18, mist * 0.14))
                hazeCurve.point1 = CGPoint(x: 0.25, y: min(0.38, 0.25 + mist * 0.09))
                hazeCurve.point2 = CGPoint(x: 0.50, y: min(0.58, 0.50 + mist * 0.04))
                hazeCurve.point3 = CGPoint(x: 0.75, y: max(0.68, 0.75 - mist * 0.03))
                hazeCurve.point4 = CGPoint(x: 1.0, y: max(0.90, 1.0 - mist * 0.06))
                if let out = hazeCurve.outputImage {
                    image = out
                }
            }
        }

        // 6. Clarity (清晰度 — midtone local contrast)
        if abs(basic.clarity) > 0.001 {
            let c = basic.clarity / 100.0
            if c > 0 {
                let clarityFilter = CIFilter.unsharpMask()
                clarityFilter.inputImage = image.clampedToExtent()
                clarityFilter.radius = Float(max(6.0, longEdge * 0.012))
                clarityFilter.intensity = Float(c * 0.65)
                if let out = clarityFilter.outputImage {
                    image = out.cropped(to: extent)
                }
            } else {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = image.clampedToExtent()
                blur.radius = Float(max(4.0, longEdge * 0.008))
                if let blurred = blur.outputImage?.cropped(to: extent) {
                    let dissolve = CIFilter.dissolveTransition()
                    dissolve.inputImage = image
                    dissolve.targetImage = blurred
                    dissolve.time = Float(min(0.42, -c * 0.38))
                    if let out = dissolve.outputImage {
                        image = out.cropped(to: extent)
                    }
                }
            }
        }

        // 7. Texture (纹理 — fine high-frequency detail)
        if abs(basic.texture) > 0.001 {
            let t = basic.texture / 100.0
            if t > 0 {
                let sharpen = CIFilter.sharpenLuminance()
                sharpen.inputImage = image.clampedToExtent()
                sharpen.sharpness = Float(t * 0.85)
                sharpen.radius = Float(max(1.2, longEdge * 0.0018))
                if let out = sharpen.outputImage {
                    image = out.cropped(to: extent)
                }
            } else {
                let fineBlur = CIFilter.gaussianBlur()
                fineBlur.inputImage = image.clampedToExtent()
                fineBlur.radius = Float(max(1.0, longEdge * 0.0022))
                if let blurred = fineBlur.outputImage?.cropped(to: extent) {
                    let dissolve = CIFilter.dissolveTransition()
                    dissolve.inputImage = image
                    dissolve.targetImage = blurred
                    dissolve.time = Float(min(0.45, -t * 0.42))
                    if let out = dissolve.outputImage {
                        image = out.cropped(to: extent)
                    }
                }
            }
        }

        // 8. Vibrance (鲜艳度 — skin-tone-aware saturation)
        if abs(basic.vibrance) > 0.001 {
            let vibFilter = CIFilter.vibrance()
            vibFilter.inputImage = image
            vibFilter.amount = Float((basic.vibrance / 100.0) * 0.85)
            if let out = vibFilter.outputImage {
                image = out
            }
        }

        // 9. Contrast & Saturation (对比度 / 饱和度)
        if abs(basic.contrast) > 0.001 || abs(basic.saturation) > 0.001 {
            let colorFilter = CIFilter.colorControls()
            colorFilter.inputImage = image
            colorFilter.contrast = Float(max(0.25, 1.0 + (basic.contrast / 100.0) * 0.45))
            colorFilter.saturation = Float(max(0.0, 1.0 + (basic.saturation / 100.0) * 0.85))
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
        overlayMaskLayerID: UUID? = nil,
        visualizeRangeSwatchID: UUID? = nil,
        refineSmartBrushEdges: Bool = true
    ) -> CGImage? {
        autoreleasepool {
            let ci = applyGrade(
                grade,
                to: proxy.proxyCIImage,
                applyColorAdjustments: !showOriginal,
                applyCrop: applyCrop,
                maskImages: maskImages,
                overlayMaskLayerID: showOriginal ? nil : overlayMaskLayerID,
                visualizeRangeSwatchID: showOriginal ? nil : visualizeRangeSwatchID,
                isPreview: true,
                refineSmartBrushEdges: refineSmartBrushEdges,
                lensMetadata: proxy.lensMetadata
            )
            return ciContext.createCGImage(
                ci,
                from: ci.extent,
                format: .RGBA8,
                colorSpace: displayP3ColorSpace
            )
        }
    }

    /// Preview-only GPU overlay highlighting shadow-clipped pixels in blue and highlight-clipped pixels in red.
    public func applyClippingOverlay(
        to cgImage: CGImage,
        showShadowClipping: Bool,
        showHighlightClipping: Bool
    ) -> CGImage? {
        autoreleasepool {
            clippingOverlayProcessor.apply(
                to: cgImage,
                ciContext: ciContext,
                displayP3ColorSpace: displayP3ColorSpace,
                showShadowClipping: showShadowClipping,
                showHighlightClipping: showHighlightClipping
            )
        }
    }

    /// Renders a WB-neutral (temperature = 0, tint = 0) preview image preserving rotation, crop, lens correction,
    /// and exposure so white balance eyedropper sampling is 100% deterministic at any coordinate.
    public func renderWhiteBalanceBaseCGImage(
        proxy: PhotoProxyPayload,
        grade: PhotoGradeSettings
    ) -> CGImage? {
        autoreleasepool {
            var neutralGrade = PhotoGradeSettings(
                exposure: grade.exposure,
                crop: grade.crop,
                cropAspect: grade.cropAspect,
                rotationQuarterTurns: grade.rotationQuarterTurns,
                lensCorrection: grade.lensCorrection
            )
            neutralGrade.temperature = 0
            neutralGrade.tint = 0
            let ci = applyGrade(
                neutralGrade,
                to: proxy.proxyCIImage,
                applyColorAdjustments: true,
                applyCrop: true,
                maskImages: [:],
                overlayMaskLayerID: nil,
                visualizeRangeSwatchID: nil,
                isPreview: true,
                refineSmartBrushEdges: false,
                lensMetadata: proxy.lensMetadata
            )
            return ciContext.createCGImage(
                ci,
                from: ci.extent,
                format: .RGBA8,
                colorSpace: displayP3ColorSpace
            )
        }
    }

    /// Solves `(temperature, tint)` from a 5x5 average patch at `normalizedPoint` on a WB-neutral base image.
    public func solveWhiteBalance(
        at normalizedPoint: CGPoint,
        in baseCGImage: CGImage
    ) -> PhotoWhiteBalanceSampleResult {
        autoreleasepool {
            whiteBalanceSolver.solve(
                at: normalizedPoint,
                in: baseCGImage,
                ciContext: ciContext,
                displayP3ColorSpace: displayP3ColorSpace
            )
        }
    }

    /// Estimates natural Auto White Balance from a WB-neutral base image.
    public func solveAutoWhiteBalance(in baseCGImage: CGImage) -> (temperature: Double, tint: Double) {
        autoreleasepool {
            whiteBalanceSolver.solveAutoWhiteBalance(
                in: baseCGImage,
                ciContext: ciContext,
                displayP3ColorSpace: displayP3ColorSpace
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
        var config = ExportConfiguration.preset(.originalHigh)
        config.photoFormat = format
        return try exportFullResolution(
            fromURL: url,
            grade: grade,
            configuration: config,
            outputURL: outputURL,
            maskImages: maskImages
        )
    }

    public func exportFullResolution(
        fromURL url: URL,
        grade: PhotoGradeSettings,
        configuration: ExportConfiguration,
        outputURL: URL,
        maskImages: [PhotoMaskKind: CIImage] = [:]
    ) throws -> PhotoExportResult {
        try autoreleasepool {
            let ext = url.pathExtension
            let isRAW = PhotoSupportedFormats.isRAWExtension(ext)
            let rawProps = extractRawProperties(fromURL: url)
            let originalProps = configuration.preserveEXIF ? sanitizedMetadata(rawProps) : [:]

            let targetMaxLongEdge = requiredSourceLongEdge(for: grade, configuration: configuration)
            let fullCI: CIImage
            let usedFallback: Bool
            let hasEmbeddedLens: Bool
            if isRAW {
                let decoded = try decodeFullResolutionRAW(url: url, targetMaxLongEdge: targetMaxLongEdge)
                fullCI = decoded.image
                usedFallback = decoded.usedFallback
                hasEmbeddedLens = decoded.hasEmbeddedLensCorrection
            } else {
                fullCI = try decodeFullResolutionStandard(url: url, targetMaxLongEdge: targetMaxLongEdge)
                usedFallback = false
                hasEmbeddedLens = false
            }
            let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: hasEmbeddedLens)

            return try writeFullResolutionImage(
                ciImage: fullCI,
                originalProperties: originalProps,
                grade: grade,
                configuration: configuration,
                outputURL: outputURL,
                usedPreviewFallback: usedFallback,
                maskImages: maskImages,
                lensMetadata: lensMeta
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
        var config = ExportConfiguration.preset(.originalHigh)
        config.photoFormat = format
        return try exportFullResolution(
            fromData: data,
            filename: filename,
            fileExtension: fileExtension,
            grade: grade,
            configuration: config,
            outputURL: outputURL,
            maskImages: maskImages
        )
    }

    public func exportFullResolution(
        fromData data: Data,
        filename: String,
        fileExtension: String,
        grade: PhotoGradeSettings,
        configuration: ExportConfiguration,
        outputURL: URL,
        maskImages: [PhotoMaskKind: CIImage] = [:]
    ) throws -> PhotoExportResult {
        try autoreleasepool {
            let isRAW = PhotoSupportedFormats.isRAWExtension(fileExtension)
            let rawProps = extractRawProperties(fromData: data)
            let originalProps = configuration.preserveEXIF ? sanitizedMetadata(rawProps) : [:]
            let targetMaxLongEdge = requiredSourceLongEdge(for: grade, configuration: configuration)

            let fullCI: CIImage
            let usedFallback: Bool
            let hasEmbeddedLens: Bool
            if isRAW {
                let decoded = try decodeFullResolutionRAW(
                    data: data,
                    filename: filename,
                    fileExtension: fileExtension,
                    targetMaxLongEdge: targetMaxLongEdge
                )
                fullCI = decoded.image
                usedFallback = decoded.usedFallback
                hasEmbeddedLens = decoded.hasEmbeddedLensCorrection
            } else {
                fullCI = try decodeFullResolutionStandard(data: data, filename: filename, targetMaxLongEdge: targetMaxLongEdge)
                usedFallback = false
                hasEmbeddedLens = false
            }
            let lensMeta = extractLensMetadata(from: rawProps, hasEmbeddedRAWLensCorrection: hasEmbeddedLens)

            return try writeFullResolutionImage(
                ciImage: fullCI,
                originalProperties: originalProps,
                grade: grade,
                configuration: configuration,
                outputURL: outputURL,
                usedPreviewFallback: usedFallback,
                maskImages: maskImages,
                lensMetadata: lensMeta
            )
        }
    }

    // MARK: - Private Decode & Export Helpers

    /// Computes the minimum source long edge needed before crop so RAW demosaic can scale early when exporting resized presets.
    private func requiredSourceLongEdge(for grade: PhotoGradeSettings, configuration: ExportConfiguration) -> CGFloat? {
        guard let maxLongEdge = configuration.photoDimensionLimit.maxLongEdge, maxLongEdge > 0 else {
            return nil
        }
        let target = CGFloat(maxLongEdge)
        guard grade.crop.isCropped else {
            return target
        }
        let minCropFactor = max(0.05, min(CGFloat(grade.crop.width), CGFloat(grade.crop.height)))
        return ceil(target / minCropFactor)
    }

    private func decodeFullResolutionRAW(
        url: URL,
        targetMaxLongEdge: CGFloat? = nil
    ) throws -> (image: CIImage, usedFallback: Bool, hasEmbeddedLensCorrection: Bool) {
        if let rawFilter = CIRAWFilter(imageURL: url) {
            if let targetMaxLongEdge {
                let maxNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                rawFilter.scaleFactor = maxNative > 0 ? Float(min(1.0, targetMaxLongEdge / maxNative)) : 1.0
            } else {
                rawFilter.scaleFactor = 1.0
            }
            rawFilter.isDraftModeEnabled = false
            let hasEmbeddedLens = rawFilter.isLensCorrectionSupported
            if hasEmbeddedLens {
                rawFilter.isLensCorrectionEnabled = true
            }
            if let output = rawFilter.outputImage, output.extent.width > 0 {
                return (normalizeOrigin(output), false, hasEmbeddedLens)
            }
            if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                return (normalizeOrigin(preview), true, false)
            }
        }
        if let fallback = decodeEmbeddedPreviewFallback(fromURL: url, maxLongEdge: targetMaxLongEdge.map { Int(ceil($0)) }) {
            return (fallback, true, false)
        }
        throw PhotoEngineError.unreadableImage(url.lastPathComponent)
    }

    private func decodeFullResolutionRAW(
        data: Data,
        filename: String,
        fileExtension: String,
        targetMaxLongEdge: CGFloat? = nil
    ) throws -> (image: CIImage, usedFallback: Bool, hasEmbeddedLensCorrection: Bool) {
        let hint = PhotoSupportedFormats.typeIdentifierHint(forFileExtension: fileExtension)
        if let rawFilter = CIRAWFilter(imageData: data, identifierHint: hint) {
            if let targetMaxLongEdge {
                let maxNative = max(rawFilter.nativeSize.width, rawFilter.nativeSize.height)
                rawFilter.scaleFactor = maxNative > 0 ? Float(min(1.0, targetMaxLongEdge / maxNative)) : 1.0
            } else {
                rawFilter.scaleFactor = 1.0
            }
            rawFilter.isDraftModeEnabled = false
            let hasEmbeddedLens = rawFilter.isLensCorrectionSupported
            if hasEmbeddedLens {
                rawFilter.isLensCorrectionEnabled = true
            }
            if let output = rawFilter.outputImage, output.extent.width > 0 {
                return (normalizeOrigin(output), false, hasEmbeddedLens)
            }
            if let preview = rawFilter.previewImage, preview.extent.width > 0 {
                return (normalizeOrigin(preview), true, false)
            }
        }
        if let fallback = decodeEmbeddedPreviewFallback(fromData: data, maxLongEdge: targetMaxLongEdge.map { Int(ceil($0)) }) {
            return (fallback, true, false)
        }
        throw PhotoEngineError.unreadableImage(filename)
    }

    private func decodeFullResolutionStandard(url: URL, targetMaxLongEdge: CGFloat? = nil) throws -> CIImage {
        if let targetMaxLongEdge,
           let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            if let dims = orientedDimensions(from: props),
               CGFloat(max(dims.width, dims.height)) > targetMaxLongEdge * 1.05 {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(ceil(targetMaxLongEdge)),
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
                    return normalizeOrigin(CIImage(cgImage: cg))
                }
            }
        }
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

    private func decodeFullResolutionStandard(data: Data, filename: String, targetMaxLongEdge: CGFloat? = nil) throws -> CIImage {
        if let targetMaxLongEdge,
           let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            if let dims = orientedDimensions(from: props),
               CGFloat(max(dims.width, dims.height)) > targetMaxLongEdge * 1.05 {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(ceil(targetMaxLongEdge)),
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
                    return normalizeOrigin(CIImage(cgImage: cg))
                }
            }
        }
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
        configuration: ExportConfiguration,
        outputURL: URL,
        usedPreviewFallback: Bool,
        maskImages: [PhotoMaskKind: CIImage] = [:],
        lensMetadata: PhotoLensMetadata = .empty
    ) throws -> PhotoExportResult {
        let renderContext = acquireExportContext()
        defer { renderContext.clearCaches() }

        var graded = applyGrade(
            grade,
            to: ciImage,
            applyColorAdjustments: true,
            applyCrop: true,
            maskImages: maskImages,
            lensMetadata: lensMetadata
        )
        if let maxLongEdge = configuration.photoDimensionLimit.maxLongEdge {
            graded = downscaleIfNeeded(graded, maxLongEdge: CGFloat(maxLongEdge))
        }

        let targetColorSpace = (configuration.photoColorSpace == .sRGB)
            ? srgbColorSpace
            : displayP3ColorSpace

        let outputWidth = max(1, Int(graded.extent.width.rounded()))
        let outputHeight = max(1, Int(graded.extent.height.rounded()))
        let quality = min(max(configuration.photoQuality, 0.60), 1.0)

        var metadata: [CFString: Any] = configuration.preserveEXIF ? originalProperties : [:]
        // Baked pixels are already upright and cropped; enforce orientation = 1 to prevent double-rotation.
        metadata[kCGImagePropertyOrientation] = 1
        metadata[kCGImagePropertyPixelWidth] = outputWidth
        metadata[kCGImagePropertyPixelHeight] = outputHeight
        if configuration.preserveEXIF,
           var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }

        try? FileManager.default.removeItem(at: outputURL)

        // Fast hardware-accelerated direct GPU encode path (skips 128MB intermediate CGImage allocation on 32MP RAWs).
        let imageWithMetadata = graded.settingProperties(metadata as [AnyHashable: Any])
        let directEncodeSucceeded: Bool = {
            do {
                switch configuration.photoFormat {
                case .jpeg:
                    try renderContext.writeJPEGRepresentation(
                        of: imageWithMetadata,
                        to: outputURL,
                        colorSpace: targetColorSpace,
                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
                    )
                case .heic:
                    try renderContext.writeHEIFRepresentation(
                        of: imageWithMetadata,
                        to: outputURL,
                        format: .RGBA8,
                        colorSpace: targetColorSpace,
                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
                    )
                case .png:
                    try renderContext.writePNGRepresentation(
                        of: imageWithMetadata,
                        to: outputURL,
                        format: .RGBA8,
                        colorSpace: targetColorSpace,
                        options: [:]
                    )
                }
                let writtenSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                return writtenSize > 0
            } catch {
                try? FileManager.default.removeItem(at: outputURL)
                return false
            }
        }()

        if directEncodeSucceeded {
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return PhotoExportResult(
                outputURL: outputURL,
                pixelWidth: outputWidth,
                pixelHeight: outputHeight,
                fileSizeBytes: fileSize,
                usedPreviewFallback: usedPreviewFallback
            )
        }

        // Fallback: CGImage + CGImageDestination path.
        guard let cgImage = renderContext.createCGImage(
            graded,
            from: graded.extent,
            format: .RGBA8,
            colorSpace: targetColorSpace
        ) else {
            throw PhotoEngineError.renderFailed
        }

        let utTypeIdentifier: CFString
        switch configuration.photoFormat {
        case .jpeg:
            utTypeIdentifier = UTType.jpeg.identifier as CFString
        case .heic:
            utTypeIdentifier = UTType.heic.identifier as CFString
        case .png:
            utTypeIdentifier = UTType.png.identifier as CFString
        }

        try? FileManager.default.removeItem(at: outputURL)
        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, utTypeIdentifier, 1, nil) else {
            throw PhotoEngineError.destinationCreationFailed
        }

        metadata[kCGImagePropertyPixelWidth] = cgImage.width
        metadata[kCGImagePropertyPixelHeight] = cgImage.height
        if configuration.photoFormat.supportsCompressionQuality {
            metadata[kCGImageDestinationLossyCompressionQuality] = quality
        }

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

    private func extractRawProperties(fromURL url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }
        return props
    }

    private func extractRawProperties(fromData data: Data) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }
        return props
    }

    private func extractLensMetadata(
        from props: [CFString: Any],
        hasEmbeddedRAWLensCorrection: Bool
    ) -> PhotoLensMetadata {
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let cameraMake = tiff?[kCGImagePropertyTIFFMake] as? String
        let cameraModel = tiff?[kCGImagePropertyTIFFModel] as? String
        let lensMake = exif?[kCGImagePropertyExifLensMake] as? String
        let lensModel = exif?[kCGImagePropertyExifLensModel] as? String
        let focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        let fNumber = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        return PhotoLensMetadata(
            cameraMake: cameraMake,
            cameraModel: cameraModel,
            lensMake: lensMake,
            lensModel: lensModel,
            focalLengthMM: focalLength,
            apertureFNumber: fNumber,
            hasEmbeddedRAWLensCorrection: hasEmbeddedRAWLensCorrection
        )
    }

    private func extractEXIFProperties(fromURL url: URL) -> [CFString: Any] {
        sanitizedMetadata(extractRawProperties(fromURL: url))
    }

    private func extractEXIFProperties(fromData data: Data) -> [CFString: Any] {
        sanitizedMetadata(extractRawProperties(fromData: data))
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

    /// Bakes a decoded ~2048px CIRAWFilter output once into a 16-bit half-float extended-linear CGImage so
    /// subsequent grading, histograms, preset thumbs, and Smart Enhance never re-evaluate the 32MP RAW graph.
    private func materializeRAWProxy(_ image: CIImage) -> CIImage {
        autoreleasepool {
            let oriented = normalizeOrigin(image)
            let extent = oriented.extent
            guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
                return oriented
            }
            if let baked = analysisCIContext.createCGImage(
                oriented,
                from: extent,
                format: .RGBAh,
                colorSpace: workingColorSpace
            ) {
                return normalizeOrigin(CIImage(cgImage: baked))
            }
            return oriented
        }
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
