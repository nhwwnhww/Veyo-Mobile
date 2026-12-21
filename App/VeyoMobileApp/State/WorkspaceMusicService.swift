import AVFoundation
import Foundation
import VeyoMobileCore

public enum WorkspaceMusicError: LocalizedError, Sendable {
    case invalidCatalogURL
    case invalidCatalogPayload(String)
    case downloadFailed(String)
    case noAudioTrackInVideo
    case exportFailed(String)
    case invalidAudioDuration

    public var errorDescription: String? {
        switch self {
        case .invalidCatalogURL:
            return "Google Drive 曲库链接格式无效，请粘贴 catalog.json 的公开分享链接或文件 ID。"
        case .invalidCatalogPayload(let detail):
            return "曲库清单解析失败：\(detail)"
        case .downloadFailed(let detail):
            return "音乐下载失败：\(detail)"
        case .noAudioTrackInVideo:
            return "所选视频不包含音轨，无法提取音频。"
        case .exportFailed(let detail):
            return "音频提取失败：\(detail)"
        case .invalidAudioDuration:
            return "无法读取该音频文件的有效时长。"
        }
    }
}

/// Fetches a `catalog.json` manifest from a public Google Drive file link or direct HTTPS URL.
public struct GoogleDrivePublicMusicCatalog: WorkspaceMusicCatalogProvider, Sendable {
    public let providerName = "Google Drive 公共曲库"
    public let catalogSource: String

    public init(catalogSource: String) {
        self.catalogSource = catalogSource
    }

    public func fetchCatalog() async throws -> WorkspaceMusicCatalogDocument {
        guard let primaryURL = GoogleDriveURLResolver.directDownloadURL(from: catalogSource) else {
            throw WorkspaceMusicError.invalidCatalogURL
        }

        let data = try await Self.fetchDataWithFallback(
            primary: primaryURL,
            fallback: GoogleDriveURLResolver.fallbackDirectDownloadURL(from: catalogSource)
        )

        if let head = String(data: data.prefix(64), encoding: .utf8)?.lowercased(),
           head.contains("<!doctype html") || head.contains("<html") {
            throw WorkspaceMusicError.invalidCatalogPayload(
                "链接返回了网页而非 JSON，请确认 Google Drive 文件已设为「知道链接的任何人可查看」。"
            )
        }

        do {
            let decoder = JSONDecoder()
            return try decoder.decode(WorkspaceMusicCatalogDocument.self, from: data)
        } catch {
            throw WorkspaceMusicError.invalidCatalogPayload(error.localizedDescription)
        }
    }

    static func fetchDataWithFallback(primary: URL, fallback: URL?) async throws -> Data {
        do {
            let (data, response) = try await URLSession.shared.data(from: primary)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty {
                let isHTML = String(data: data.prefix(64), encoding: .utf8)?
                    .lowercased()
                    .contains("<html") ?? false
                if !isHTML {
                    return data
                }
            }
        } catch {
            if fallback == nil {
                throw WorkspaceMusicError.downloadFailed(error.localizedDescription)
            }
        }

        if let fallback {
            let (data, response) = try await URLSession.shared.data(from: fallback)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw WorkspaceMusicError.downloadFailed("HTTP \(http.statusCode)")
            }
            return data
        }

        throw WorkspaceMusicError.downloadFailed("无法从云端拉取文件，请检查网络连接与分享权限。")
    }
}

/// Manages local persistent project music storage, Google Drive cache, video audio extraction, and waveform sampling.
public enum WorkspaceMusicStorage {
    public static let catalogURLDefaultsKey = "veyo.workspace.music.googleDriveCatalogURL"

    public static var persistentMusicRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport
            .appendingPathComponent("VeyoMobile", isDirectory: true)
            .appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var cloudCacheRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("VeyoMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func resolveLocalURL(forRelativePath relativePath: String) -> URL {
        persistentMusicRoot.appendingPathComponent(relativePath)
    }

    public static func cachedURLIfPresent(for entry: WorkspaceMusicCatalogEntry) -> URL? {
        let filename = sanitizedCacheFilename(for: entry)
        let url = cloudCacheRoot.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return size > 1024 ? url : nil
    }

    private static func sanitizedCacheFilename(for entry: WorkspaceMusicCatalogEntry) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let safeID = entry.id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return "\(String(safeID)).\(entry.resolvedFileExtension)"
    }

    /// Downloads a catalog track to `Caches/VeyoMusic/` (or returns existing cached copy).
    public static func downloadCatalogTrack(_ entry: WorkspaceMusicCatalogEntry) async throws -> URL {
        if let existing = cachedURLIfPresent(for: entry) {
            return existing
        }
        guard let primaryURL = entry.resolvedDownloadURL else {
            throw WorkspaceMusicError.downloadFailed("曲目缺少有效的下载地址或 Google Drive 文件 ID。")
        }

        let fallbackInput = entry.driveFileID ?? entry.downloadURL ?? ""
        let fallbackURL = GoogleDriveURLResolver.fallbackDirectDownloadURL(from: fallbackInput)
        let data = try await GoogleDrivePublicMusicCatalog.fetchDataWithFallback(
            primary: primaryURL,
            fallback: fallbackURL
        )

        if let head = String(data: data.prefix(64), encoding: .utf8)?.lowercased(),
           head.contains("<!doctype html") || head.contains("<html") {
            throw WorkspaceMusicError.downloadFailed("Google Drive 返回了网页而非音频文件，请确认文件权限为公开可读。")
        }

        let dest = cloudCacheRoot.appendingPathComponent(sanitizedCacheFilename(for: entry))
        try data.write(to: dest, options: .atomic)
        return dest
    }

    /// Imports a downloaded Google Drive / Flow Music catalog entry into persistent project storage.
    public static func importCatalogTrack(
        _ entry: WorkspaceMusicCatalogEntry,
        preferredTimelineDuration: Double? = nil
    ) async throws -> WorkspaceAudioClip {
        let cachedURL = try await downloadCatalogTrack(entry)
        return try await importLocalAudioFile(
            from: cachedURL,
            title: entry.title,
            artist: entry.artist,
            sourceKind: entry.resolvedSourceKind,
            remoteCatalogID: entry.id,
            preferredTimelineDuration: preferredTimelineDuration
        )
    }

    /// Copies a local audio file into persistent storage and builds a `WorkspaceAudioClip` with waveform peaks.
    public static func importLocalAudioFile(
        from sourceURL: URL,
        title: String? = nil,
        artist: String? = nil,
        sourceKind: WorkspaceAudioSourceKind = .localFile,
        remoteCatalogID: String? = nil,
        preferredTimelineDuration: Double? = nil
    ) async throws -> WorkspaceAudioClip {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let ext = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension.lowercased()
        let filename = "\(UUID().uuidString).\(ext)"
        let destURL = persistentMusicRoot.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        let resolvedTitle: String
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedTitle = title
        } else {
            resolvedTitle = sourceURL.deletingPathExtension().lastPathComponent
        }

        return try await buildClipMetadata(
            destURL: destURL,
            relativePath: filename,
            title: resolvedTitle,
            artist: artist,
            sourceKind: sourceKind,
            remoteCatalogID: remoteCatalogID,
            preferredTimelineDuration: preferredTimelineDuration
        )
    }

    /// Extracts the audio track from a video file (e.g., picked from Photos) into an `.m4a` in persistent storage.
    public static func extractAudioFromVideo(
        videoURL: URL,
        title: String? = nil,
        preferredTimelineDuration: Double? = nil
    ) async throws -> WorkspaceAudioClip {
        let asset = AVURLAsset(url: videoURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw WorkspaceMusicError.noAudioTrackInVideo
        }

        let filename = "\(UUID().uuidString).m4a"
        let destURL = persistentMusicRoot.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }

        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw WorkspaceMusicError.exportFailed("无法初始化音频导出会话。")
        }

        do {
            try await exportSession.export(to: destURL, as: .m4a)
        } catch {
            throw WorkspaceMusicError.exportFailed(error.localizedDescription)
        }

        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!
            : "提取的音频"

        return try await buildClipMetadata(
            destURL: destURL,
            relativePath: filename,
            title: resolvedTitle,
            artist: nil,
            sourceKind: .extractedFromVideo,
            remoteCatalogID: nil,
            preferredTimelineDuration: preferredTimelineDuration
        )
    }

    private static func buildClipMetadata(
        destURL: URL,
        relativePath: String,
        title: String,
        artist: String?,
        sourceKind: WorkspaceAudioSourceKind,
        remoteCatalogID: String?,
        preferredTimelineDuration: Double?
    ) async throws -> WorkspaceAudioClip {
        let asset = AVURLAsset(url: destURL)
        let durationCM = try await asset.load(.duration)
        let totalDuration = CMTimeGetSeconds(durationCM)
        guard totalDuration.isFinite && totalDuration >= 0.2 else {
            try? FileManager.default.removeItem(at: destURL)
            throw WorkspaceMusicError.invalidAudioDuration
        }

        let initialEnd: Double
        if let preferred = preferredTimelineDuration, preferred >= 1.0 {
            initialEnd = min(totalDuration, preferred)
        } else {
            initialEnd = totalDuration
        }

        let peaks = await sampleWaveformPeaks(url: destURL, targetBins: 72)

        return WorkspaceAudioClip(
            title: title,
            artist: artist,
            sourceKind: sourceKind,
            localRelativePath: relativePath,
            remoteCatalogID: remoteCatalogID,
            timelineStartSeconds: 0,
            sourceStartSeconds: 0,
            sourceEndSeconds: max(0.2, initialEnd),
            sourceTotalDurationSeconds: totalDuration,
            volume: 0.85,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            waveformPeaks: peaks
        )
    }

    /// Reads PCM audio samples off the main thread and downsamples into normalized `[0...1]` peak bars.
    public static func sampleWaveformPeaks(url: URL, targetBins: Int = 72) async -> [Float] {
        await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let reader = try? AVAssetReader(asset: asset) else {
                return Self.fallbackWaveform(bins: targetBins)
            }

            let outputSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 8000,
                AVNumberOfChannelsKey: 1
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                return Self.fallbackWaveform(bins: targetBins)
            }
            reader.add(output)
            guard reader.startReading() else {
                return Self.fallbackWaveform(bins: targetBins)
            }

            var downsampled: [Float] = []
            downsampled.reserveCapacity(2048)
            let strideStep = 64

            while let sampleBuffer = output.copyNextSampleBuffer() {
                guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
                var length = 0
                var dataPointer: UnsafeMutablePointer<Int8>?
                let status = CMBlockBufferGetDataPointer(
                    blockBuffer,
                    atOffset: 0,
                    lengthAtOffsetOut: nil,
                    totalLengthOut: &length,
                    dataPointerOut: &dataPointer
                )
                guard status == kCMBlockBufferNoErr, let ptr = dataPointer, length >= 2 else { continue }
                let sampleCount = length / MemoryLayout<Int16>.size
                ptr.withMemoryRebound(to: Int16.self, capacity: sampleCount) { int16Ptr in
                    var idx = 0
                    while idx < sampleCount {
                        let end = min(idx + strideStep, sampleCount)
                        var localMax: Int32 = 0
                        for i in idx..<end {
                            let v = abs(Int32(int16Ptr[i]))
                            if v > localMax { localMax = v }
                        }
                        downsampled.append(Float(localMax) / Float(Int16.max))
                        idx = end
                    }
                }
            }

            guard !downsampled.isEmpty else {
                return Self.fallbackWaveform(bins: targetBins)
            }

            let bins = max(16, targetBins)
            var result = [Float](repeating: 0.15, count: bins)
            let step = Double(downsampled.count) / Double(bins)
            var globalMax: Float = 0.001

            for b in 0..<bins {
                let start = Int(Double(b) * step)
                let end = min(downsampled.count, max(start + 1, Int(Double(b + 1) * step)))
                var peak: Float = 0
                for i in start..<end {
                    if downsampled[i] > peak { peak = downsampled[i] }
                }
                result[b] = peak
                if peak > globalMax { globalMax = peak }
            }

            return result.map { max(0.12, min(1.0, $0 / globalMax)) }
        }.value
    }

    private static func fallbackWaveform(bins: Int) -> [Float] {
        (0..<max(16, bins)).map { i in
            let wave = 0.45 + 0.35 * sin(Float(i) * 0.45) * cos(Float(i) * 0.19)
            return max(0.15, min(0.95, abs(wave)))
        }
    }
}
