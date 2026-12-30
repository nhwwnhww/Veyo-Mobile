@preconcurrency import AVFoundation
#if os(iOS)
import AVFAudio
#endif
import CoreMedia
import CoreVideo
import Foundation
import os
import QuartzCore
import VeyoMobileCore

/// Track 1 Hardware Decoder: Zero-copy `AVFoundation` / VideoToolbox decoder for
/// Canon EOS R6 V 4K 10-bit 4:2:2 XF-HEVC S (`C-Log2` / `C-Log3`) and standard `.mp4`/`.mov` clips.
@MainActor
public final class AVFoundationFrameDecoder: VideoFrameDecoder {
    private nonisolated static let minimumHVCCLength = 22
    private nonisolated static let hvccChromaByteOffset = 16
    private nonisolated static let hvccBitDepthByteOffset = 17
    private nonisolated static let minimumAVCCLength = 7

    public let sourceURL: URL?
    public let metadata: VideoClipMetadata
    public let orientation: VideoDisplayOrientation

    private let asset: AVAsset
    private let player: AVPlayer
    private let playerItem: AVPlayerItem
    private let videoOutput: AVPlayerItemVideoOutput

    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var lastRequestedSeekSeconds: Double?
    private var isSeeking = false
    private var isClosed = false
    private var playbackRequested = false

    public var onPlaybackDidEnd: (@MainActor () -> Void)?
    public var onMediaUnavailable: (@MainActor (_ reason: String) -> Void)?

    public var durationSeconds: Double {
        metadata.durationSeconds
    }

    public var currentTimeSeconds: Double {
        let sec = player.currentTime().seconds
        return (sec.isFinite && sec >= 0) ? sec : 0
    }

    public var isPlaying: Bool {
        playbackRequested && (player.timeControlStatus != .paused || player.rate > 0)
    }

    public var canPlayFrames: Bool { true }

    private init(
        sourceURL: URL?,
        asset: AVAsset,
        metadata: VideoClipMetadata,
        orientation: VideoDisplayOrientation
    ) {
        self.sourceURL = sourceURL
        self.asset = asset
        self.metadata = metadata
        self.orientation = orientation

        let outputSettings: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: Self.preferredLivePlaybackPixelFormat(for: metadata),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: outputSettings)
        output.suppressesPlayerRendering = true

        let item = AVPlayerItem(asset: asset)
        item.add(output)

        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.actionAtItemEnd = .pause
        avPlayer.automaticallyWaitsToMinimizeStalling = false

        self.videoOutput = output
        self.playerItem = item
        self.player = avPlayer

        self.endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playbackRequested = false
                self.player.pause()
                self.onPlaybackDidEnd?()
            }
        }

        self.failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleItemUnavailable("外接存储读取中断，媒体已离线。")
            }
        }

        self.stalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.isSourceReachable() {
                    self.handleItemUnavailable("外接存储已断开，读取受阻。")
                }
            }
        }

        self.statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let failed = (observedItem.status == .failed)
            guard failed else { return }
            Task { @MainActor [weak self] in
                self?.handleItemUnavailable("媒体读取失败，外接存储可能已断开。")
            }
        }
    }

    public func isSourceReachable() -> Bool {
        guard let sourceURL else {
            return playerItem.status != .failed
        }
        let reachable = (try? sourceURL.checkResourceIsReachable()) == true
        return reachable && FileManager.default.fileExists(atPath: sourceURL.path)
    }

    private func handleItemUnavailable(_ reason: String) {
        guard !isClosed else { return }
        playbackRequested = false
        player.pause()
        onMediaUnavailable?(reason)
    }

    /// Probes metadata and prepares zero-copy VideoToolbox output, also grabbing an immediate initial frame.
    public static func open(url: URL) async throws -> (decoder: AVFoundationFrameDecoder, initialFrame: DecodedVideoFrame?) {
        let probe = try await probeMetadataAndOrientation(from: url)
        let decoder = AVFoundationFrameDecoder(
            sourceURL: url,
            asset: probe.asset,
            metadata: probe.metadata,
            orientation: probe.orientation
        )
        let initialFrame = await Self.extractFirstFrame(from: probe.asset, metadata: probe.metadata)
        return (decoder, initialFrame)
    }

    /// Zero-copy opener for PhotoKit `AVAsset` (`PHAsset`) without duplicating the media file to sandbox.
    public static func open(
        asset: AVAsset,
        filename: String,
        fileSizeBytes: Int64? = nil,
        sourceURL: URL? = nil
    ) async throws -> (decoder: AVFoundationFrameDecoder, initialFrame: DecodedVideoFrame?) {
        let probed = try await probeMetadataAndOrientation(
            asset: asset,
            filename: filename,
            fileSizeBytes: fileSizeBytes
        )
        let decoder = AVFoundationFrameDecoder(
            sourceURL: sourceURL ?? (asset as? AVURLAsset)?.url,
            asset: asset,
            metadata: probed.metadata,
            orientation: probed.orientation
        )
        let initialFrame = await Self.extractFirstFrame(from: asset, metadata: probed.metadata)
        return (decoder, initialFrame)
    }

    #if os(iOS)
    private nonisolated static let audioSessionQueue = DispatchQueue(
        label: "com.veyo.mobile.audioSession",
        qos: .userInitiated
    )

    private nonisolated static func configureAudioSessionAsync() {
        audioSessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
    }
    #endif

    public func play() {
        guard !isClosed else { return }
        #if os(iOS)
        Self.configureAudioSessionAsync()
        #endif
        if currentTimeSeconds >= max(0, durationSeconds - 0.05) {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        playbackRequested = true
        videoOutput.requestNotificationOfMediaDataChange(withAdvanceInterval: 0.03)
        player.play()
    }

    public func pause() {
        playbackRequested = false
        player.pause()
    }

    public func seek(to seconds: Double, accurate: Bool) async {
        guard !isClosed else { return }
        let clamped = min(max(0, seconds), max(0, durationSeconds))
        lastRequestedSeekSeconds = clamped
        if isSeeking {
            return
        }
        isSeeking = true
        defer { isSeeking = false }

        while let target = lastRequestedSeekSeconds {
            lastRequestedSeekSeconds = nil
            let cmTime = CMTime(seconds: target, preferredTimescale: 600)
            let tolerance = accurate
                ? CMTime.zero
                : CMTime(seconds: 0.05, preferredTimescale: 600)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                player.seek(to: cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                    continuation.resume()
                }
            }
        }
    }

    public func pullFrameForDisplay(hostTime: CFTimeInterval) -> DecodedVideoFrame? {
        guard !isClosed else { return nil }
        let itemTime = videoOutput.itemTime(forHostTime: hostTime)
        guard itemTime.isValid, videoOutput.hasNewPixelBuffer(forItemTime: itemTime) else {
            return nil
        }
        var presentationTime = CMTime.invalid
        guard let pixelBuffer = videoOutput.copyPixelBuffer(
            forItemTime: itemTime,
            itemTimeForDisplay: &presentationTime
        ) else {
            return nil
        }
        return DecodedVideoFrame(
            pixelBuffer: pixelBuffer,
            presentationTime: presentationTime.isValid ? presentationTime : itemTime
        )
    }

    public func pullFrameAtCurrentTime() -> DecodedVideoFrame? {
        guard !isClosed else { return nil }
        let candidates = [
            videoOutput.itemTime(forHostTime: CACurrentMediaTime()),
            player.currentTime(),
        ]
        for candidate in candidates where candidate.isValid && !candidate.isIndefinite {
            var presentationTime = CMTime.invalid
            if videoOutput.hasNewPixelBuffer(forItemTime: candidate),
               let pixelBuffer = videoOutput.copyPixelBuffer(
                   forItemTime: candidate,
                   itemTimeForDisplay: &presentationTime
               ) {
                return DecodedVideoFrame(
                    pixelBuffer: pixelBuffer,
                    presentationTime: presentationTime.isValid ? presentationTime : candidate
                )
            }
        }
        let fallbackTime = player.currentTime()
        if fallbackTime.isValid && !fallbackTime.isIndefinite {
            var presentationTime = CMTime.invalid
            if let pixelBuffer = videoOutput.copyPixelBuffer(
                forItemTime: fallbackTime,
                itemTimeForDisplay: &presentationTime
            ) {
                return DecodedVideoFrame(
                    pixelBuffer: pixelBuffer,
                    presentationTime: presentationTime.isValid ? presentationTime : fallbackTime
                )
            }
        }
        return nil
    }

    public func close() {
        isClosed = true
        playbackRequested = false
        player.pause()
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
            self.failedObserver = nil
        }
        if let stalledObserver {
            NotificationCenter.default.removeObserver(stalledObserver)
            self.stalledObserver = nil
        }
        playerItem.remove(videoOutput)
        player.replaceCurrentItem(with: nil)
    }

    // MARK: - Pixel Format Preferences

    /// Live `AVPlayerItemVideoOutput` format optimized for zero-copy 30/60fps VideoToolbox playback on A18 Pro.
    public nonisolated static func preferredLivePlaybackPixelFormat(for metadata: VideoClipMetadata?) -> OSType {
        let is10Bit = (metadata?.bitDepth ?? 8) >= 10
        let isFullRange = metadata?.isFullRange ?? false
        if is10Bit {
            return isFullRange
                ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return isFullRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    public nonisolated static func preferredOutputPixelFormat(for metadata: VideoClipMetadata?) -> OSType {
        let is10Bit = (metadata?.bitDepth ?? 8) >= 10
        let is422 = metadata?.chromaSubsampling == .yuv422
        let isFullRange = metadata?.isFullRange ?? false
        if is10Bit && is422 {
            return isFullRange
                ? kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        }
        if is10Bit {
            return isFullRange
                ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return isFullRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    public nonisolated static func preferredReaderPixelFormats(for metadata: VideoClipMetadata?) -> [OSType] {
        let primary = preferredOutputPixelFormat(for: metadata)
        let fallbacks: [OSType] = [
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        var result: [OSType] = [primary]
        for fmt in fallbacks where !result.contains(fmt) {
            result.append(fmt)
        }
        return result
    }

    // MARK: - Initial Frame & Metadata Probe

    private nonisolated static func extractFirstFrame(
        from asset: AVAsset,
        metadata: VideoClipMetadata
    ) async -> DecodedVideoFrame? {
        guard let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
              let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: preferredReaderPixelFormats(for: metadata),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: settings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { return nil }
        reader.add(trackOutput)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1.0, preferredTimescale: 600))
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }

        while let sample = trackOutput.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(sample) {
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                return DecodedVideoFrame(pixelBuffer: pb, presentationTime: pts.isValid ? pts : .zero)
            }
        }
        return nil
    }

    public nonisolated static func probeMetadataAndOrientation(
        from url: URL
    ) async throws -> (asset: AVURLAsset, metadata: VideoClipMetadata, orientation: VideoDisplayOrientation) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw VideoEngineError.unreadableAsset("文件不存在：\(url.lastPathComponent)")
        }
        let asset = AVURLAsset(url: url)
        let fileSizeBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let probed = try await probeMetadataAndOrientation(
            asset: asset,
            filename: url.lastPathComponent,
            fileSizeBytes: fileSizeBytes
        )
        return (asset, probed.metadata, probed.orientation)
    }

    public nonisolated static func probeMetadataAndOrientation(
        asset: AVAsset,
        filename: String,
        fileSizeBytes: Int64? = nil
    ) async throws -> (metadata: VideoClipMetadata, orientation: VideoDisplayOrientation) {
        let isReadable = try await asset.load(.isReadable)
        guard isReadable else {
            throw VideoEngineError.unreadableAsset("AVFoundation 无法读取 \(filename)")
        }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoEngineError.missingVideoTrack
        }
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let durationCM = try await asset.load(.duration)
        let durationSeconds = (durationCM.isValid && !durationCM.isIndefinite && durationCM.seconds.isFinite)
            ? max(0, durationCM.seconds)
            : 0

        let (naturalSize, preferredTransform, nominalFPS, minFrameDurCM, formatDescriptions) =
            try await videoTrack.load(
                .naturalSize,
                .preferredTransform,
                .nominalFrameRate,
                .minFrameDuration,
                .formatDescriptions
            )

        let orientation = VideoDisplayOrientation(preferredTransform: preferredTransform)
        let displaySize = naturalSize.applying(preferredTransform)
        let pixelWidth = max(0, Int(abs(displaySize.width).rounded()))
        let pixelHeight = max(0, Int(abs(displaySize.height).rounded()))

        let nominalFrameRate: Double
        if nominalFPS > 0 && nominalFPS.isFinite {
            nominalFrameRate = Double(nominalFPS)
        } else if minFrameDurCM.isValid && !minFrameDurCM.isIndefinite && minFrameDurCM.seconds > 0 {
            nominalFrameRate = 1.0 / minFrameDurCM.seconds
        } else {
            nominalFrameRate = 0
        }

        let formatInfo = extractFormatInfo(from: formatDescriptions.first)
        let probe = await extractMetadataItems(from: asset, videoTrack: videoTrack)

        let logHint = detectLogProfileHint(
            filename: filename,
            cameraMake: probe.cameraMake,
            cameraModel: probe.cameraModel,
            metadataStrings: probe.allStrings,
            bitDepth: formatInfo.bitDepth,
            chromaSubsampling: formatInfo.chromaSubsampling,
            transferFunction: formatInfo.transferFunction
        )

        let metadata = VideoClipMetadata(
            filename: filename,
            fileSizeBytes: fileSizeBytes,
            containerKind: .standardVideo,
            durationSeconds: durationSeconds,
            nominalFrameRate: nominalFrameRate,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            codecFourCC: formatInfo.codecFourCC,
            codecDisplayName: formatInfo.codecDisplayName,
            bitDepth: formatInfo.bitDepth,
            chromaSubsampling: formatInfo.chromaSubsampling,
            isFullRange: formatInfo.isFullRange,
            colorPrimaries: formatInfo.colorPrimaries,
            transferFunction: formatInfo.transferFunction,
            ycbcrMatrix: formatInfo.ycbcrMatrix,
            cameraMake: probe.cameraMake,
            cameraModel: probe.cameraModel,
            compressorVersion: nil,
            hasAudio: !audioTracks.isEmpty,
            logProfileHint: logHint
        )

        return (metadata, orientation)
    }

    // MARK: - Format Description & hvcC/avcC Bit-Depth Parsing

    private struct FormatInfo {
        var codecFourCC: String = ""
        var codecDisplayName: String = "Unknown"
        var bitDepth: Int?
        var chromaSubsampling: ChromaSubsampling?
        var isFullRange: Bool?
        var colorPrimaries: String?
        var transferFunction: String?
        var ycbcrMatrix: String?
    }

    private nonisolated static func extractFormatInfo(from description: CMFormatDescription?) -> FormatInfo {
        guard let description else { return FormatInfo() }
        let subType = CMFormatDescriptionGetMediaSubType(description)
        let fourCC = fourCCString(from: subType)
        let displayName = codecDisplayName(for: fourCC)

        let colorPrimaries = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
        ) as? String
        let transferFunction = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_TransferFunction
        ) as? String
        let ycbcrMatrix = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix
        ) as? String

        let isFullRange: Bool?
        if let rawFullRange = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_FullRangeVideo
        ) {
            if let boolVal = rawFullRange as? Bool {
                isFullRange = boolVal
            } else if let numVal = rawFullRange as? NSNumber {
                isFullRange = numVal.boolValue
            } else {
                isFullRange = nil
            }
        } else {
            isFullRange = nil
        }

        var bitDepth: Int?
        if let bitsVal = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_BitsPerComponent
        ) as? NSNumber, bitsVal.intValue > 0 {
            bitDepth = bitsVal.intValue
        }

        var chromaSubsampling: ChromaSubsampling?
        if let atoms = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any] {
            if let hvccData = atoms["hvcC"] as? Data {
                let parsed = parseHVCCConfiguration(hvccData)
                bitDepth = parsed.bitDepth ?? bitDepth
                chromaSubsampling = parsed.chromaSubsampling ?? chromaSubsampling
            } else if let avccData = atoms["avcC"] as? Data {
                let parsed = parseAVCCConfiguration(avccData)
                bitDepth = parsed.bitDepth ?? bitDepth
                chromaSubsampling = parsed.chromaSubsampling ?? chromaSubsampling
            }
        }

        return FormatInfo(
            codecFourCC: fourCC,
            codecDisplayName: displayName,
            bitDepth: bitDepth,
            chromaSubsampling: chromaSubsampling,
            isFullRange: isFullRange,
            colorPrimaries: colorPrimaries,
            transferFunction: transferFunction,
            ycbcrMatrix: ycbcrMatrix
        )
    }

    public nonisolated static func parseHVCCConfiguration(
        _ data: Data
    ) -> (bitDepth: Int?, chromaSubsampling: ChromaSubsampling?) {
        guard data.count >= minimumHVCCLength else { return (nil, nil) }
        let chromaByte = data[data.startIndex + hvccChromaByteOffset]
        let bitDepthByte = data[data.startIndex + hvccBitDepthByteOffset]

        let chroma: ChromaSubsampling?
        switch chromaByte & 0x03 {
        case 1: chroma = .yuv420
        case 2: chroma = .yuv422
        case 3: chroma = .yuv444
        default: chroma = nil
        }
        let bitDepth = 8 + Int(bitDepthByte & 0x07)
        return (bitDepth, chroma)
    }

    public nonisolated static func parseAVCCConfiguration(
        _ data: Data
    ) -> (bitDepth: Int?, chromaSubsampling: ChromaSubsampling?) {
        guard data.count >= minimumAVCCLength else { return (nil, nil) }
        let start = data.startIndex
        guard data[start] == 1 else { return (nil, nil) }
        let profileIDC = data[start + 1]
        let numSPS = Int(data[start + 5] & 0x1F)
        var cursor = start + 6

        for _ in 0..<numSPS {
            guard cursor + 2 <= data.endIndex else { return (nil, nil) }
            let spsLen = (Int(data[cursor]) << 8) | Int(data[cursor + 1])
            cursor += 2
            guard cursor + spsLen <= data.endIndex else { return (nil, nil) }
            cursor += spsLen
        }
        guard cursor < data.endIndex else { return fallbackAVCCProfile(profileIDC) }
        let numPPS = Int(data[cursor])
        cursor += 1
        for _ in 0..<numPPS {
            guard cursor + 2 <= data.endIndex else { return fallbackAVCCProfile(profileIDC) }
            let ppsLen = (Int(data[cursor]) << 8) | Int(data[cursor + 1])
            cursor += 2
            guard cursor + ppsLen <= data.endIndex else { return fallbackAVCCProfile(profileIDC) }
            cursor += ppsLen
        }

        let highProfiles: Set<UInt8> = [100, 110, 122, 144, 244]
        if highProfiles.contains(profileIDC), cursor + 3 <= data.endIndex {
            let chroma: ChromaSubsampling?
            switch data[cursor] & 0x03 {
            case 1: chroma = .yuv420
            case 2: chroma = .yuv422
            case 3: chroma = .yuv444
            default: chroma = nil
            }
            let bitDepth = 8 + Int(data[cursor + 1] & 0x07)
            let validBitDepth = (8...14).contains(bitDepth) ? bitDepth : nil
            if validBitDepth != nil || chroma != nil {
                return (validBitDepth, chroma)
            }
        }
        return fallbackAVCCProfile(profileIDC)
    }

    private nonisolated static func fallbackAVCCProfile(
        _ profileIDC: UInt8
    ) -> (bitDepth: Int?, chromaSubsampling: ChromaSubsampling?) {
        switch profileIDC {
        case 66, 77, 88, 100: (8, .yuv420)
        case 110: (10, .yuv420)
        case 122: (10, .yuv422)
        case 44, 244: (10, .yuv444)
        default: (nil, nil)
        }
    }

    private nonisolated static func extractMetadataItems(
        from asset: AVAsset,
        videoTrack: AVAssetTrack
    ) async -> (cameraMake: String?, cameraModel: String?, allStrings: [String]) {
        var items: [AVMetadataItem] = []
        if let common = try? await asset.load(.commonMetadata) { items.append(contentsOf: common) }
        if let assetMeta = try? await asset.load(.metadata) { items.append(contentsOf: assetMeta) }
        if let trackMeta = try? await videoTrack.load(.metadata) { items.append(contentsOf: trackMeta) }

        var cameraMake: String?
        var cameraModel: String?
        var allStrings: [String] = []

        for item in items {
            let keyName = (item.commonKey?.rawValue ?? item.identifier?.rawValue ?? "").lowercased()
            if let str = try? await item.load(.stringValue), !str.isEmpty {
                allStrings.append(str)
                if cameraMake == nil && (keyName.contains("make") || keyName.contains("manufacturer")) {
                    cameraMake = str
                } else if cameraModel == nil && keyName.contains("model") {
                    cameraModel = str
                }
            }
        }
        return (cameraMake, cameraModel, allStrings)
    }

    public nonisolated static func detectLogProfileHint(
        filename: String,
        cameraMake: String?,
        cameraModel: String?,
        metadataStrings: [String],
        bitDepth: Int?,
        chromaSubsampling: ChromaSubsampling?,
        transferFunction: String?
    ) -> LogProfileHint {
        let transferLower = transferFunction?.lowercased() ?? ""
        let allTextLower = ([cameraMake, cameraModel].compactMap { $0 } + metadataStrings)
            .joined(separator: " ")
            .lowercased()
        let isDJICamera = allTextLower.contains("dji")
            || allTextLower.contains("osmo")
            || allTextLower.contains("action 5")
            || allTextLower.contains("action 4")
            || allTextLower.contains("pocket 3")
            || isDJIFilename(filename)

        let isHLGTransfer = transferLower.contains("hlg")
            || transferLower.contains("2100")
            || transferLower.contains("arib_std_b67")

        if isDJICamera && isHLGTransfer {
            return .djiHLGProbable
        }

        if isHLGTransfer ||
            transferLower.contains("2084") ||
            transferLower.contains("pq") {
            return .none
        }

        if allTextLower.contains("d-log m") ||
            allTextLower.contains("dlog-m") ||
            allTextLower.contains("dlogm") ||
            allTextLower.contains("d_log_m") {
            return .djiDLogMProbable
        }

        if transferLower.contains("applelog") ||
            transferLower.contains("apple_log") ||
            transferLower.contains("apple log") ||
            allTextLower.contains("applelog") ||
            allTextLower.contains("apple log") {
            return .appleLogProbable
        }

        if transferLower.contains("canonlog2") ||
            transferLower.contains("c-log2") ||
            allTextLower.contains("canonlog2") ||
            allTextLower.contains("canon log 2") ||
            allTextLower.contains("c-log2") {
            return .canonLog2Probable
        }

        if transferLower.contains("canonlog3") ||
            transferLower.contains("c-log3") ||
            allTextLower.contains("canonlog3") ||
            allTextLower.contains("canon log 3") ||
            allTextLower.contains("c-log3") {
            return .canonLog3Probable
        }

        if isDJICamera && (bitDepth ?? 0) >= 10 {
            return .djiDLogMProbable
        }

        let isCanonCamera = allTextLower.contains("canon") || isCanonFilename(filename)
        guard isCanonCamera, (bitDepth ?? 0) >= 10, chromaSubsampling == .yuv422 else {
            return .none
        }
        let transferAllowsLog = transferFunction == nil || transferLower.isEmpty || transferLower == "linear"
        return transferAllowsLog ? .canonLog3Probable : .none
    }

    private nonisolated static func isDJIFilename(_ filename: String) -> Bool {
        let upper = filename.uppercased()
        return upper.hasPrefix("DJI_") || upper.hasPrefix("OSMO_")
    }

    private nonisolated static func isCanonFilename(_ filename: String) -> Bool {
        let upper = filename.uppercased()
        if upper.hasPrefix("MVI_") { return true }
        let stem = URL(fileURLWithPath: upper).deletingPathExtension().lastPathComponent
        if stem.hasPrefix("C"), stem.count >= 5 {
            return stem.dropFirst().prefix(4).allSatisfy(\.isNumber)
        }
        return false
    }

    public nonisolated static func fourCCString(from code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        return String(bytes.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "?" })
    }

    public nonisolated static func codecDisplayName(for fourCC: String) -> String {
        switch fourCC.lowercased() {
        case "hvc1", "hev1", "h265": "HEVC"
        case "avc1", "avc3", "h264": "H.264"
        case "apch": "ProRes 422 HQ"
        case "apcn": "ProRes 422"
        case "apcs": "ProRes 422 LT"
        case "apco": "ProRes 422 Proxy"
        case "ap4h": "ProRes 4444"
        case "ap4x": "ProRes 4444 XQ"
        default: fourCC.isEmpty ? "Unknown" : fourCC
        }
    }
}
