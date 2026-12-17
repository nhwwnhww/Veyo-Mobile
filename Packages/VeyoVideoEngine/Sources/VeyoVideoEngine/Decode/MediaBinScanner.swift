@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import VeyoMobileCore

/// Lightweight descriptor produced when scanning USB-C folders or files in place.
public struct ScannedMediaFile: Sendable, Equatable {
    public let url: URL
    public let relativePath: String?
    public let captureDate: Date
    public let fileSizeBytes: Int64?
    public let containerKind: MediaContainerKind
    public let assetType: MediaAssetType

    public init(
        url: URL,
        relativePath: String? = nil,
        captureDate: Date,
        fileSizeBytes: Int64?,
        containerKind: MediaContainerKind,
        assetType: MediaAssetType = .video
    ) {
        self.url = url
        self.relativePath = relativePath
        self.captureDate = captureDate
        self.fileSizeBytes = fileSizeBytes
        self.containerKind = containerKind
        self.assetType = assetType
    }
}

/// Recursive in-place media scanner and card thumbnail/metadata loader for Media Bin.
public enum MediaBinScanner {
    public static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "crm"]
    public static let supportedPhotoExtensions: Set<String> = [
        "cr3", "cr2", "dng", "arw", "nef", "raf",
        "heic", "heif", "jpg", "jpeg", "png", "tif", "tiff"
    ]
    public static let supportedExtensions: Set<String> = supportedVideoExtensions.union(supportedPhotoExtensions)

    public static func assetType(forFileExtension ext: String) -> MediaAssetType {
        supportedPhotoExtensions.contains(ext.lowercased()) ? .photo : .video
    }

    public static func scan(urls: [URL]) -> [ScannedMediaFile] {
        let fm = FileManager.default
        var results: [ScannedMediaFile] = []
        var seenPaths: Set<String> = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .creationDateKey, .contentModificationDateKey, .fileSizeKey]

        for root in urls {
            let values = try? root.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                let rootPath = root.standardizedFileURL.path
                if let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        appendIfSupported(fileURL, rootPath: rootPath, seenPaths: &seenPaths, into: &results)
                    }
                }
            } else {
                appendIfSupported(root, rootPath: nil, seenPaths: &seenPaths, into: &results)
            }
        }

        return results
    }

    private static func appendIfSupported(
        _ url: URL,
        rootPath: String?,
        seenPaths: inout Set<String>,
        into results: inout [ScannedMediaFile]
    ) {
        let name = url.lastPathComponent
        if name.hasPrefix("._") { return }
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { return }

        let standardized = url.standardizedFileURL.path
        guard !seenPaths.contains(standardized) else { return }

        let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey, .fileSizeKey])
        guard vals?.isDirectory != true else { return }

        seenPaths.insert(standardized)
        let relPath: String?
        if let rootPath {
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            relPath = standardized.hasPrefix(prefix) ? String(standardized.dropFirst(prefix.count)) : name
        } else {
            relPath = name
        }
        let captureDate = vals?.creationDate ?? vals?.contentModificationDate ?? Date()
        let fileSize = vals?.fileSize.map(Int64.init)
        let type = assetType(forFileExtension: ext)
        let kind: MediaContainerKind = (ext == "crm") ? .canonCRM : .standardVideo
        results.append(ScannedMediaFile(
            url: url,
            relativePath: relPath,
            captureDate: captureDate,
            fileSizeBytes: fileSize,
            containerKind: kind,
            assetType: type
        ))
    }

    /// Probes clip metadata for Media Bin card display without allocating playback buffers.
    public static func probeMetadata(for url: URL) async -> VideoClipMetadata? {
        let ext = url.pathExtension.lowercased()
        guard !supportedPhotoExtensions.contains(ext) else {
            return nil
        }
        if ext == "crm" {
            return (try? CRMContainerParser.parse(url: url))?.toClipMetadata(filename: url.lastPathComponent)
        }
        return (try? await AVFoundationFrameDecoder.probeMetadataAndOrientation(from: url))?.metadata
    }

    /// Generates a lightweight 16:9 poster thumbnail for Media Bin cards (never used in playback).
    public static func generateThumbnail(for url: URL, maxPixelSize: Int = 360) async -> CGImage? {
        let ext = url.pathExtension.lowercased()
        guard ext != "crm", !supportedPhotoExtensions.contains(ext), maxPixelSize > 0 else {
            return nil
        }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isReadable)) == true else {
            return nil
        }
        let durationSeconds = (try? await asset.load(.duration).seconds) ?? 0
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let targetSec = (durationSeconds.isFinite && durationSeconds > 0) ? durationSeconds * 0.1 : 0
        let targetTime = CMTime(seconds: targetSec, preferredTimescale: 600)
        if let result = try? await generator.image(at: targetTime) {
            return result.image
        }
        if targetSec > 0, let fallback = try? await generator.image(at: .zero) {
            return fallback.image
        }
        return nil
    }
}
