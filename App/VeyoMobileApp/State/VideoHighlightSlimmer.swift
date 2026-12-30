import AVFoundation
@preconcurrency import CoreLocation
import Foundation
@preconcurrency import Photos
import VeyoMobileCore

/// Output descriptor for one verified slimmed physical video file on disk.
public struct SlimmedHighlightFileResult: Sendable {
    public let mergedRange: VideoHighlightMergedRange
    public let outputURL: URL
    public let fileSizeBytes: Int64
    public let actualDurationSeconds: Double
}

/// Summary returned after Step 1 ("Save as New Clip") completes and every output file is verified,
/// before asking the user for explicit consent to delete the bloated original video.
public struct SavedHighlightClipsSummary: Equatable, Sendable {
    public let clipCount: Int
    public let totalOutputBytes: Int64
    public let originalFileBytes: Int64
    public let savedToPhotosCount: Int
    public let retainedDurationSeconds: Double
    public let originalDurationSeconds: Double
    public let handleSeconds: Double

    public var estimatedFreedBytes: Int64 {
        max(0, originalFileBytes - totalOutputBytes)
    }

    public var estimatedSavingsPercent: Int {
        if originalFileBytes > 0 {
            let ratio = max(0, min(1, Double(originalFileBytes - totalOutputBytes) / Double(originalFileBytes)))
            return Int((ratio * 100).rounded())
        }
        guard originalDurationSeconds > 0 else { return 0 }
        let ratio = max(0, min(1, (originalDurationSeconds - retainedDurationSeconds) / originalDurationSeconds))
        return Int((ratio * 100).rounded())
    }
}

private struct SendableLocationBox: @unchecked Sendable {
    let location: CLLocation?
}

public enum VideoHighlightSlimmerError: Error, LocalizedError, Sendable {
    case noHighlightsPlanned
    case exportSessionCreationFailed
    case exportFailed(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noHighlightsPlanned:
            return "请先至少标记一段高光片段。"
        case .exportSessionCreationFailed:
            return "无法创建无损视频拆切会话。"
        case .exportFailed(let reason):
            return "高光无损拆切失败：\(reason)"
        case .verificationFailed(let reason):
            return "新生成的高光文件校验失败，已保留原视频：\(reason)"
        }
    }
}

/// Lossless passthrough video highlight extractor.
/// Cuts `[In - 15s, Out + 15s]` merged windows via `AVAssetExportPresetPassthrough` (zero re-encoding)
/// and verifies every output file is readable before the caller deletes the original bloated video.
public enum VideoHighlightSlimmer {
    public static func extractSlimmedFiles(
        sourceURL: URL,
        projectID: UUID,
        baseFilename: String,
        mergedRanges: [VideoHighlightMergedRange],
        destinationDirectory: URL? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [SlimmedHighlightFileResult] {
        guard !mergedRanges.isEmpty else {
            throw VideoHighlightSlimmerError.noHighlightsPlanned
        }

        let fm = FileManager.default
        let outputDir: URL
        if let destinationDirectory {
            outputDir = destinationDirectory
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            outputDir = appSupport
                .appendingPathComponent("VeyoMobile", isDirectory: true)
                .appendingPathComponent("SlimmedHighlights", isDirectory: true)
                .appendingPathComponent(projectID.uuidString, isDirectory: true)
        }
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let asset = AVURLAsset(url: sourceURL)
        let ext = sourceURL.pathExtension.lowercased()
        let outputFileType: AVFileType = (ext == "mp4" || ext == "m4v") ? .mp4 : .mov
        let outExt = (outputFileType == .mp4) ? "mp4" : "mov"
        let stem = (baseFilename as NSString).deletingPathExtension
        let safeStem = stem.isEmpty ? "Veyo_Highlight" : stem

        var results: [SlimmedHighlightFileResult] = []
        results.reserveCapacity(mergedRanges.count)

        do {
            for (index, range) in mergedRanges.enumerated() {
                onProgress?(index + 1, mergedRanges.count)

                let shortToken = UUID().uuidString.prefix(6)
                let filename = "\(safeStem)_HL\(index + 1)_\(shortToken).\(outExt)"
                let destURL = outputDir.appendingPathComponent(filename, isDirectory: false)
                if fm.fileExists(atPath: destURL.path) {
                    try? fm.removeItem(at: destURL)
                }

                let startCM = CMTime(seconds: range.paddedStart, preferredTimescale: 600)
                let durCM = CMTime(seconds: max(0.25, range.paddedDurationSeconds), preferredTimescale: 600)
                let timeRange = CMTimeRange(start: startCM, duration: durCM)

                try await exportSingleRange(
                    asset: asset,
                    timeRange: timeRange,
                    destinationURL: destURL,
                    preferredFileType: outputFileType
                )

                // Verify output exists, is non-empty, and has a valid playable duration before ever touching source!
                let attrs = try fm.attributesOfItem(atPath: destURL.path)
                let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard sizeBytes > 1024 else {
                    throw VideoHighlightSlimmerError.verificationFailed("输出文件体积异常（\(sizeBytes) bytes）")
                }

                let verifyAsset = AVURLAsset(url: destURL)
                let actualDur = try await verifyAsset.load(.duration).seconds
                guard actualDur.isFinite, actualDur > 0.1 else {
                    throw VideoHighlightSlimmerError.verificationFailed("输出视频无法解析有效时长")
                }

                results.append(SlimmedHighlightFileResult(
                    mergedRange: range,
                    outputURL: destURL,
                    fileSizeBytes: sizeBytes,
                    actualDurationSeconds: actualDur
                ))
            }
            return results
        } catch {
            // Roll back partial files on any failure so we leave zero orphan fragments and never delete the original.
            for partial in results {
                try? fm.removeItem(at: partial.outputURL)
            }
            throw error
        }
    }

    private static func exportSingleRange(
        asset: AVURLAsset,
        timeRange: CMTimeRange,
        destinationURL: URL,
        preferredFileType: AVFileType
    ) async throws {
        // Prefer zero-reencode Passthrough; fall back to HighestQuality only if container rejects passthrough.
        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        var lastError: Error?

        for preset in presets {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                continue
            }
            let supported = session.supportedFileTypes
            let chosenType: AVFileType
            if supported.contains(preferredFileType) {
                chosenType = preferredFileType
            } else if supported.contains(.mov) {
                chosenType = .mov
            } else if supported.contains(.mp4) {
                chosenType = .mp4
            } else if let first = supported.first {
                chosenType = first
            } else {
                continue
            }

            session.timeRange = timeRange
            session.shouldOptimizeForNetworkUse = false

            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }

            do {
                try await session.export(to: destinationURL, as: chosenType)
                return
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw VideoHighlightSlimmerError.exportFailed(lastError.localizedDescription)
        }
        throw VideoHighlightSlimmerError.exportSessionCreationFailed
    }

    /// Saves a verified slimmed video file as a new clip in iOS Photos Library ("Save as New Clip" semantics),
    /// preserving original capture date and GPS location when available.
    public static func saveVideoToPhotosLibrary(
        fileURL: URL,
        creationDate: Date?,
        location: CLLocation?
    ) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw VideoHighlightSlimmerError.exportFailed("未获得系统「照片」写入权限")
        }
        let locBox = SendableLocationBox(location: location)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = fileURL.lastPathComponent
            options.shouldMoveFile = false
            request.addResource(with: .video, fileURL: fileURL, options: options)
            if let creationDate {
                request.creationDate = creationDate
            }
            if let loc = locBox.location {
                request.location = loc
            }
        }
    }
}
