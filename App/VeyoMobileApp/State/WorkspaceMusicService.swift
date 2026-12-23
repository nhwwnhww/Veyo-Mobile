import Accelerate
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

// MARK: - On-Device Apple Accelerate (vDSP) Beat & Climax Analyzer

/// Pure Apple-native offline audio analyzer (`AVAssetReader` + `Accelerate/vDSP` FFT).
/// Detects BPM, rhythmic beat grid, 4/4 downbeats, high-energy climax drops, and suggested entry points.
public enum WorkspaceBeatAnalyzer {
    public static func analyze(url: URL) async -> WorkspaceAudioBeatAnalysis {
        await Task.detached(priority: .userInitiated) {
            let sampleRate: Double = 11025.0
            guard let samples = await readMonoFloatSamples(url: url, sampleRate: sampleRate), samples.count > 2048 else {
                return fallbackAnalysis(durationSeconds: 30)
            }

            let totalDuration = Double(samples.count) / sampleRate
            let frameSize = 512
            let hopSize = 256
            let hopSeconds = Double(hopSize) / sampleRate
            let frameCount = max(0, (samples.count - frameSize) / hopSize)
            guard frameCount > 16 else {
                return fallbackAnalysis(durationSeconds: totalDuration)
            }

            // Setup vDSP real FFT (length 512 -> log2n = 9)
            let log2n = vDSP_Length(9)
            guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
                return fallbackAnalysis(durationSeconds: totalDuration)
            }
            defer { vDSP_destroy_fftsetup(fftSetup) }

            let halfN = frameSize / 2
            var hannWindow = [Float](repeating: 0, count: frameSize)
            vDSP_hann_window(&hannWindow, vDSP_Length(frameSize), Int32(vDSP_HANN_NORM))

            var windowed = [Float](repeating: 0, count: frameSize)
            var realPart = [Float](repeating: 0, count: halfN)
            var imagPart = [Float](repeating: 0, count: halfN)
            var magnitudes = [Float](repeating: 0, count: halfN)
            var prevMagnitudes = [Float](repeating: 0, count: halfN)

            // Low-band bin indices for kick/sub-bass (40Hz ... 185Hz at 11025Hz / 512 = 21.53 Hz/bin)
            let lowBinStart = 2
            let lowBinEnd = min(halfN - 1, 9)

            var onsetCurve = [Float](repeating: 0, count: frameCount)
            var rmsCurve = [Float](repeating: 0, count: frameCount)

            for frameIdx in 0..<frameCount {
                let offset = frameIdx * hopSize
                samples.withUnsafeBufferPointer { bufPtr in
                    guard let base = bufPtr.baseAddress else { return }
                    let framePtr = base.advanced(by: offset)
                    var rms: Float = 0
                    vDSP_rmsqv(framePtr, 1, &rms, vDSP_Length(frameSize))
                    rmsCurve[frameIdx] = rms
                    vDSP_vmul(framePtr, 1, hannWindow, 1, &windowed, 1, vDSP_Length(frameSize))
                }

                realPart.withUnsafeMutableBufferPointer { rBuf in
                    imagPart.withUnsafeMutableBufferPointer { iBuf in
                        var splitComplex = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                        windowed.withUnsafeBytes { rawBytes in
                            let complexPtr = rawBytes.bindMemory(to: DSPComplex.self)
                            vDSP_ctoz(complexPtr.baseAddress!, 2, &splitComplex, 1, vDSP_Length(halfN))
                        }
                        vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvabs(&splitComplex, 1, &magnitudes, 1, vDSP_Length(halfN))
                    }
                }

                var lowFlux: Float = 0
                var fullFlux: Float = 0
                for bin in 1..<halfN {
                    let diff = magnitudes[bin] - prevMagnitudes[bin]
                    if diff > 0 {
                        fullFlux += diff
                        if bin >= lowBinStart && bin <= lowBinEnd {
                            lowFlux += diff
                        }
                    }
                    prevMagnitudes[bin] = magnitudes[bin]
                }
                // Weight low-frequency kick/bass transients heavier for crisp video beat-sync
                onsetCurve[frameIdx] = lowFlux * 0.65 + fullFlux * 0.35
            }

            // Subtract moving-average baseline to isolate sharp rhythmic transients
            let normOnset = adaptiveThresholdCurve(onsetCurve, windowRadius: 6)
            let estimatedBPM = estimateBPM(from: normOnset, hopSeconds: hopSeconds)
            let beatPeriodFrames = max(4.0, (60.0 / estimatedBPM) / hopSeconds)

            // Find optimal rhythmic grid phase
            let phaseSteps = max(8, Int(beatPeriodFrames.rounded()))
            var bestPhase: Double = 0
            var bestPhaseScore: Float = -1
            for step in 0..<phaseSteps {
                let candidatePhase = Double(step)
                var score: Float = 0
                var cursor = candidatePhase
                while Int(cursor) < frameCount {
                    score += normOnset[Int(cursor)]
                    cursor += beatPeriodFrames
                }
                if score > bestPhaseScore {
                    bestPhaseScore = score
                    bestPhase = candidatePhase
                }
            }

            // Build snapped beat markers
            let snapRadius = max(1, Int((0.038 / hopSeconds).rounded()))
            var rawBeats: [(time: Double, strength: Float)] = []
            var cursor = bestPhase
            while Int(cursor) < frameCount {
                let center = Int(cursor.rounded())
                let lo = max(0, center - snapRadius)
                let hi = min(frameCount - 1, center + snapRadius)
                var bestIdx = center
                var bestVal = normOnset[center]
                if lo <= hi {
                    for idx in lo...hi where normOnset[idx] > bestVal {
                        bestVal = normOnset[idx]
                        bestIdx = idx
                    }
                }
                let t = Double(bestIdx) * hopSeconds
                if t > 0.08 && t < totalDuration - 0.05 {
                    rawBeats.append((time: t, strength: bestVal))
                }
                cursor += beatPeriodFrames
            }

            let maxBeatStrength = max(0.0001, rawBeats.map(\.strength).max() ?? 1)
            // Determine strongest 4/4 downbeat alignment (0..3)
            var barScores = [Float](repeating: 0, count: 4)
            for (i, b) in rawBeats.enumerated() {
                barScores[i % 4] += b.strength
            }
            let downbeatPhase = barScores.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0

            var markers: [WorkspaceBeatMarker] = []
            markers.reserveCapacity(rawBeats.count + 24)
            for (i, b) in rawBeats.enumerated() {
                let normStr = min(1.0, max(0.15, b.strength / maxBeatStrength))
                let kind: WorkspaceBeatKind = (i % 4 == downbeatPhase) ? .downbeat : .beat
                markers.append(WorkspaceBeatMarker(timeSeconds: b.time, kind: kind, strength: normStr))
            }

            // Detect macro energy climax / drop peaks using smoothed RMS + positive energy jump
            let smoothRMS = movingAverage(rmsCurve, radius: 14)
            let peakMarkers = detectClimaxPeaks(smoothRMS: smoothRMS, onsetCurve: normOnset, hopSeconds: hopSeconds, totalDuration: totalDuration)
            markers.append(contentsOf: peakMarkers)
            markers.sort { $0.timeSeconds < $1.timeSeconds }

            // Build smart entry suggestions (Start, First Downbeat, Main Climax Drop)
            var entries: [WorkspaceMusicEntrySuggestion] = [
                WorkspaceMusicEntrySuggestion(id: "start", label: "原曲开头", timeSeconds: 0)
            ]
            if let firstDownbeat = markers.first(where: { $0.kind == .downbeat && $0.timeSeconds >= 0.4 }) {
                entries.append(WorkspaceMusicEntrySuggestion(id: "first_downbeat", label: "第一强拍", timeSeconds: firstDownbeat.timeSeconds))
            }
            if let mainPeak = peakMarkers.max(by: { $0.strength < $1.strength }), mainPeak.timeSeconds >= 3.0 {
                let leadIn = max(0, mainPeak.timeSeconds - (60.0 / estimatedBPM))
                entries.append(WorkspaceMusicEntrySuggestion(id: "main_drop", label: "主高潮进曲", timeSeconds: leadIn))
            }

            return WorkspaceAudioBeatAnalysis(
                bpm: (estimatedBPM * 10).rounded() / 10,
                markers: markers,
                recommendedEntries: entries
            )
        }.value
    }

    private static func readMonoFloatSamples(url: URL, sampleRate: Double) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * 60))
        // Cap analysis window at 6 minutes to keep memory & latency tight on long tracks
        let maxSamples = Int(sampleRate * 360)

        while samples.count < maxSamples, let sampleBuffer = output.copyNextSampleBuffer() {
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
            guard status == kCMBlockBufferNoErr, let ptr = dataPointer, length >= 4 else { continue }
            let count = min(length / MemoryLayout<Float>.size, maxSamples - samples.count)
            ptr.withMemoryRebound(to: Float.self, capacity: count) { floatPtr in
                samples.append(contentsOf: UnsafeBufferPointer(start: floatPtr, count: count))
            }
        }
        return samples.isEmpty ? nil : samples
    }

    private static func adaptiveThresholdCurve(_ input: [Float], windowRadius: Int) -> [Float] {
        let n = input.count
        guard n > 0 else { return [] }
        let baseline = movingAverage(input, radius: windowRadius)
        var out = [Float](repeating: 0, count: n)
        var maxVal: Float = 0.0001
        for i in 0..<n {
            let v = max(0, input[i] - baseline[i] * 1.15)
            out[i] = v
            if v > maxVal { maxVal = v }
        }
        var invMax = 1.0 / maxVal
        vDSP_vsmul(out, 1, &invMax, &out, 1, vDSP_Length(n))
        return out
    }

    private static func movingAverage(_ input: [Float], radius: Int) -> [Float] {
        let n = input.count
        guard n > 0 else { return [] }
        var prefix = [Float](repeating: 0, count: n + 1)
        for i in 0..<n {
            prefix[i + 1] = prefix[i] + input[i]
        }
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - radius)
            let hi = min(n - 1, i + radius)
            out[i] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
        }
        return out
    }

    private static func estimateBPM(from onset: [Float], hopSeconds: Double) -> Double {
        let n = onset.count
        let minLag = max(4, Int((60.0 / 176.0) / hopSeconds))
        let maxLag = min(n / 2, Int((60.0 / 68.0) / hopSeconds))
        guard minLag < maxLag else { return 120.0 }

        var bestLag = minLag
        var bestScore: Double = -1
        for lag in minLag...maxLag {
            let overlap = n - lag
            guard overlap > 16 else { continue }
            var dot: Float = 0
            onset.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                vDSP_dotpr(base, 1, base.advanced(by: lag), 1, &dot, vDSP_Length(overlap))
            }
            let bpm = 60.0 / (Double(lag) * hopSeconds)
            // Gentle Gaussian prior favoring 96–138 BPM to avoid half/double-tempo ambiguity
            let prior = exp(-pow((bpm - 118.0) / 42.0, 2.0) * 0.5)
            let score = (Double(dot) / Double(overlap)) * (0.75 + 0.25 * prior)
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }
        return min(max(68.0, 60.0 / (Double(bestLag) * hopSeconds)), 176.0)
    }

    private static func detectClimaxPeaks(
        smoothRMS: [Float],
        onsetCurve: [Float],
        hopSeconds: Double,
        totalDuration: Double
    ) -> [WorkspaceBeatMarker] {
        let n = smoothRMS.count
        guard n > 24 else { return [] }
        let jumpHorizon = max(4, Int((0.35 / hopSeconds).rounded()))
        var energyScore = [Float](repeating: 0, count: n)
        var maxScore: Float = 0.0001

        for i in jumpHorizon..<n {
            let rise = max(0, smoothRMS[i] - smoothRMS[i - jumpHorizon])
            let score = smoothRMS[i] * 0.55 + rise * 1.45 + onsetCurve[i] * 0.35
            energyScore[i] = score
            if score > maxScore { maxScore = score }
        }

        let minGapFrames = max(12, Int((2.0 / hopSeconds).rounded()))
        let localRadius = max(6, Int((0.45 / hopSeconds).rounded()))
        var candidates: [(idx: Int, score: Float)] = []

        for i in localRadius..<(n - localRadius) {
            let val = energyScore[i] / maxScore
            guard val >= 0.32 else { continue }
            var isLocalMax = true
            for j in (i - localRadius)...(i + localRadius) where j != i {
                if energyScore[j] > energyScore[i] {
                    isLocalMax = false
                    break
                }
            }
            if isLocalMax {
                candidates.append((idx: i, score: val))
            }
        }

        // Greedy non-maximum suppression so peaks are spaced meaningfully apart
        candidates.sort { $0.score > $1.score }
        var chosen: [(idx: Int, score: Float)] = []
        for cand in candidates {
            if chosen.allSatisfy({ abs($0.idx - cand.idx) >= minGapFrames }) {
                chosen.append(cand)
            }
        }
        chosen.sort { $0.idx < $1.idx }

        return chosen.compactMap { item in
            let t = Double(item.idx) * hopSeconds
            guard t > 0.3 && t < totalDuration - 0.15 else { return nil }
            return WorkspaceBeatMarker(timeSeconds: t, kind: .peak, strength: min(1.0, max(0.3, item.score)))
        }
    }

    private static func fallbackAnalysis(durationSeconds: Double) -> WorkspaceAudioBeatAnalysis {
        let bpm = 120.0
        let step = 0.5
        var markers: [WorkspaceBeatMarker] = []
        var t = 0.5
        var idx = 0
        while t < durationSeconds - 0.2 {
            markers.append(WorkspaceBeatMarker(
                timeSeconds: t,
                kind: (idx % 4 == 0) ? .downbeat : .beat,
                strength: (idx % 4 == 0) ? 0.85 : 0.5
            ))
            t += step
            idx += 1
        }
        return WorkspaceAudioBeatAnalysis(
            bpm: bpm,
            markers: markers,
            recommendedEntries: [WorkspaceMusicEntrySuggestion(id: "start", label: "原曲开头", timeSeconds: 0)]
        )
    }
}
