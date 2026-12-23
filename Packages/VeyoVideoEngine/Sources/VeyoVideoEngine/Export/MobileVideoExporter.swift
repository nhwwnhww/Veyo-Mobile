@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import os
import VeyoMobileCore
import VideoToolbox

public enum MobileExportError: LocalizedError, Sendable {
    case invalidSource(String)
    case readerFailed(String)
    case writerFailed(String)
    case pixelBufferPoolUnavailable
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidSource(let msg): "导出源文件无效：\(msg)"
        case .readerFailed(let msg): "视频读取失败：\(msg)"
        case .writerFailed(let msg): "硬件编码器失败：\(msg)"
        case .pixelBufferPoolUnavailable: "无法分配硬件编码像素缓冲池。"
        case .cancelled: "导出已取消。"
        }
    }
}

/// Single-clip iOS hardware exporter (`AVAssetReader` -> Metal CST/Grade -> `AVAssetWriter` Rec.709 MP4).
/// Engineered with strict `autoreleasepool` scoping, single-frame buffer pool reuse, and
/// periodic `CVMetalTextureCacheFlush` to avoid iOS Jetsam OOM on 4K 10-bit clips.
public final class MobileVideoExporter: @unchecked Sendable {
    private static let cacheFlushIntervalFrames = 4
    private static let audioSampleRate: Double = 48_000
    private static let audioChannelCount: Int = 2
    private static let audioBitRate: Int = 256_000

    private let renderer: MobileVideoMetalRenderer

    public init(renderer: MobileVideoMetalRenderer) {
        self.renderer = renderer
    }

    public func export(
        sourceURL: URL,
        outputURL: URL,
        grade: MobileGradeConfiguration,
        preset: ExportPreset,
        metadata: VideoClipMetadata?,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        return try await export(
            asset: asset,
            outputURL: outputURL,
            grade: grade,
            preset: preset,
            metadata: metadata,
            onProgress: onProgress
        )
    }

    /// Zero-copy hardware export directly from an `AVAsset` (works for both URL files and PhotoKit `PHAsset`).
    public func export(
        asset: AVAsset,
        outputURL: URL,
        grade: MobileGradeConfiguration,
        preset: ExportPreset,
        metadata: VideoClipMetadata?,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw MobileExportError.invalidSource("未找到视频轨道。")
        }

        let (naturalSize, preferredTransform, nominalFPS, formatDescriptions) = try await videoTrack.load(
            .naturalSize,
            .preferredTransform,
            .nominalFrameRate,
            .formatDescriptions
        )
        let durationCM = try await asset.load(.duration)
        let durationSec = (durationCM.isValid && !durationCM.isIndefinite && durationCM.seconds.isFinite)
            ? max(0.01, durationCM.seconds)
            : 1.0

        let isTrimmed = grade.trimRange.isTrimmed(forDuration: durationSec)
        let resolvedTrim = grade.trimRange.resolved(forDuration: durationSec)
        let trimStartSec = isTrimmed ? resolvedTrim.start : 0.0
        let trimEndSec = isTrimmed ? resolvedTrim.end : durationSec
        let effectiveDurationSec = max(0.01, trimEndSec - trimStartSec)
        let trimStartCM = isTrimmed ? CMTime(seconds: trimStartSec, preferredTimescale: 600) : .zero

        let orientation = VideoDisplayOrientation(preferredTransform: preferredTransform)
        let baseDims = orientation.displayDimensions(
            forWidth: max(2, Int(abs(naturalSize.width).rounded())),
            height: max(2, Int(abs(naturalSize.height).rounded()))
        )
        let targetDims = preset.resolution.resolvedDimensions(
            sourceWidth: baseDims.width,
            sourceHeight: baseDims.height
        )
        let sourceFPS = (nominalFPS > 0 && nominalFPS.isFinite) ? Double(nominalFPS) : 24.0
        let targetFPS = preset.frameRate.targetFPS.map { min(sourceFPS, $0) } ?? sourceFPS
        let minFrameIntervalSeconds = (targetFPS < sourceFPS - 0.5) ? (0.9 / max(targetFPS, 1.0)) : 0.0

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MobileExportError.readerFailed(error.localizedDescription)
        }

        let readerSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: AVFoundationFrameDecoder.preferredReaderPixelFormats(for: metadata),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw MobileExportError.readerFailed("无法附加视频解码输出。")
        }
        reader.add(videoOutput)

        // Audio setup: skip when muted; otherwise compressed passthrough for AAC or AAC encode.
        let audioTracks = preset.includeAudio ? ((try? await asset.loadTracks(withMediaType: .audio)) ?? []) : []
        var audioOutput: AVAssetReaderTrackOutput?
        var audioInput: AVAssetWriterInput?
        var audioPassthrough = false
        if let audioTrack = audioTracks.first {
            let audioFormatDescs = (try? await audioTrack.load(.formatDescriptions)) ?? []
            let firstDesc = audioFormatDescs.first
            let subType = firstDesc.map { CMFormatDescriptionGetMediaSubType($0) }
            let isAAC = (subType == kAudioFormatMPEG4AAC)

            if isAAC, let firstDesc {
                let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
                aOut.alwaysCopiesSampleData = false
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: firstDesc)
                aIn.expectsMediaDataInRealTime = false
                if reader.canAdd(aOut) {
                    reader.add(aOut)
                    audioOutput = aOut
                    audioInput = aIn
                    audioPassthrough = true
                }
            } else {
                let pcmSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: Self.audioSampleRate,
                    AVNumberOfChannelsKey: Self.audioChannelCount,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
                let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: pcmSettings)
                aOut.alwaysCopiesSampleData = false
                let aacSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: Self.audioSampleRate,
                    AVNumberOfChannelsKey: Self.audioChannelCount,
                    AVEncoderBitRateKey: Self.audioBitRate,
                ]
                let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
                aIn.expectsMediaDataInRealTime = false
                if reader.canAdd(aOut) {
                    reader.add(aOut)
                    audioOutput = aOut
                    audioInput = aIn
                }
            }
        }
        _ = formatDescriptions
        _ = audioPassthrough

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw MobileExportError.writerFailed(error.localizedDescription)
        }

        let videoWriteSettings = Self.videoWriterSettings(
            codec: preset.codec,
            quality: preset.quality,
            width: targetDims.width,
            height: targetDims.height,
            fps: targetFPS
        )
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriteSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw MobileExportError.writerFailed("无法创建硬件视频编码输入。")
        }
        writer.add(videoInput)

        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: targetDims.width,
            kCVPixelBufferHeightKey as String: targetDims.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: adaptorAttributes
        )

        if let audioInput, writer.canAdd(audioInput) {
            writer.add(audioInput)
        } else {
            audioOutput = nil
            audioInput = nil
        }

        var exportCache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &exportCache)
        guard cacheStatus == kCVReturnSuccess, let exportCache else {
            throw VideoEngineError.textureCacheCreationFailed(cacheStatus)
        }

        if isTrimmed {
            reader.timeRange = CMTimeRange(
                start: trimStartCM,
                duration: CMTime(seconds: effectiveDurationSec, preferredTimescale: 600)
            )
        }

        guard writer.startWriting() else {
            throw MobileExportError.writerFailed(writer.error?.localizedDescription ?? "AVAssetWriter 启动失败。")
        }
        writer.startSession(atSourceTime: trimStartCM)

        guard reader.startReading() else {
            writer.cancelWriting()
            try? fm.removeItem(at: outputURL)
            throw MobileExportError.readerFailed(reader.error?.localizedDescription ?? "AVAssetReader 启动失败。")
        }

        let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let estimatedFrames = max(1, Int((effectiveDurationSec * targetFPS).rounded()))
        let startTime = CFAbsoluteTimeGetCurrent()

        let videoCtx = SendableVideoPumpContext(
            reader: reader,
            videoOutput: videoOutput,
            videoInput: videoInput,
            adaptor: adaptor,
            cache: exportCache
        )
        let audioCtx: SendableAudioPumpContext? = (audioOutput != nil && audioInput != nil)
            ? SendableAudioPumpContext(reader: reader, audioOutput: audioOutput!, audioInput: audioInput!)
            : nil
        let cancelReader = SendableCancelBox(reader: reader, writer: writer)

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await self.pumpVideoFrames(
                        context: videoCtx,
                        grade: grade,
                        orientation: orientation,
                        trimStartCM: trimStartCM,
                        trimStartSec: trimStartSec,
                        durationSec: effectiveDurationSec,
                        minFrameIntervalSeconds: minFrameIntervalSeconds,
                        estimatedFrames: estimatedFrames,
                        startTime: startTime,
                        cancelFlag: cancelFlag,
                        onProgress: onProgress
                    )
                }

                if let audioCtx {
                    group.addTask {
                        try await self.pumpAudioSamples(
                            context: audioCtx,
                            cancelFlag: cancelFlag
                        )
                    }
                }

                try await group.waitForAll()
            }

            if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                reader.cancelReading()
                writer.cancelWriting()
                try? fm.removeItem(at: outputURL)
                CVMetalTextureCacheFlush(exportCache, 0)
                throw MobileExportError.cancelled
            }

            if reader.status == .failed {
                writer.cancelWriting()
                try? fm.removeItem(at: outputURL)
                CVMetalTextureCacheFlush(exportCache, 0)
                throw MobileExportError.readerFailed(reader.error?.localizedDescription ?? "读取中断。")
            }

            await writer.finishWriting()
            CVMetalTextureCacheFlush(exportCache, 0)

            if writer.status == .failed {
                try? fm.removeItem(at: outputURL)
                throw MobileExportError.writerFailed(writer.error?.localizedDescription ?? "封装 MP4 失败。")
            }

            onProgress(ExportProgress(
                fraction: 1.0,
                framesCompleted: estimatedFrames,
                estimatedFrames: estimatedFrames,
                elapsedSeconds: CFAbsoluteTimeGetCurrent() - startTime
            ))
            return outputURL
        } onCancel: {
            cancelFlag.withLock { $0 = true }
            cancelReader.reader.cancelReading()
            cancelReader.writer.cancelWriting()
        }
    }

    // MARK: - Memory-Safe Sample Pumps

    private struct SendableVideoPumpContext: @unchecked Sendable {
        let reader: AVAssetReader
        let videoOutput: AVAssetReaderTrackOutput
        let videoInput: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let cache: CVMetalTextureCache
    }

    private struct SendableAudioPumpContext: @unchecked Sendable {
        let reader: AVAssetReader
        let audioOutput: AVAssetReaderTrackOutput
        let audioInput: AVAssetWriterInput
    }

    private struct SendableCancelBox: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
    }

    private final class PumpState: @unchecked Sendable {
        var frameCount = 0
        var isCompleted = false
        var lastAppendedSeconds: Double?
    }

    private func pumpVideoFrames(
        context: SendableVideoPumpContext,
        grade: MobileGradeConfiguration,
        orientation: VideoDisplayOrientation,
        trimStartCM: CMTime,
        trimStartSec: Double,
        durationSec: Double,
        minFrameIntervalSeconds: Double,
        estimatedFrames: Int,
        startTime: CFAbsoluteTime,
        cancelFlag: OSAllocatedUnfairLock<Bool>,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws {
        let queue = DispatchQueue(label: "com.veyo.mobile.export.video", qos: .userInitiated)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let state = PumpState()

            context.videoInput.requestMediaDataWhenReady(on: queue) {
                while context.videoInput.isReadyForMoreMediaData {
                    if state.isCompleted { return }
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        state.isCompleted = true
                        context.videoInput.markAsFinished()
                        continuation.resume(throwing: MobileExportError.cancelled)
                        return
                    }

                    // Strict per-frame autoreleasepool keeps 4K CVPixelBuffers & Metal objects from accumulating.
                    let stepResult: Result<Bool, Error> = autoreleasepool {
                        guard context.reader.status == .reading,
                              let sampleBuffer = context.videoOutput.copyNextSampleBuffer() else {
                            return .success(false)
                        }
                        guard let inputPB = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                            return .success(true)
                        }
                        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                        if trimStartCM > .zero && pts < trimStartCM {
                            return .success(true)
                        }
                        let safePTS = pts >= trimStartCM ? pts : trimStartCM
                        let ptsSec = safePTS.seconds.isFinite ? max(trimStartSec, safePTS.seconds) : trimStartSec
                        if minFrameIntervalSeconds > 0,
                           let lastSec = state.lastAppendedSeconds,
                           (ptsSec - lastSec) < minFrameIntervalSeconds {
                            return .success(true)
                        }
                        guard let pool = context.adaptor.pixelBufferPool else {
                            return .failure(MobileExportError.pixelBufferPoolUnavailable)
                        }

                        var outputPB: CVPixelBuffer?
                        let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outputPB)
                        guard poolStatus == kCVReturnSuccess, let outputPB else {
                            return .failure(MobileExportError.pixelBufferPoolUnavailable)
                        }

                        do {
                            try self.renderer.renderPixelBuffer(
                                inputPB,
                                into: outputPB,
                                outputMetalFormat: .bgra8Unorm,
                                grade: grade,
                                orientation: orientation,
                                clampUnormOutput: true,
                                textureCache: context.cache
                            )
                        } catch {
                            return .failure(error)
                        }

                        guard context.adaptor.append(outputPB, withPresentationTime: safePTS) else {
                            return .failure(MobileExportError.writerFailed("写入编码帧失败。"))
                        }

                        state.lastAppendedSeconds = ptsSec
                        state.frameCount += 1
                        if state.frameCount % Self.cacheFlushIntervalFrames == 0 {
                            CVMetalTextureCacheFlush(context.cache, 0)
                        }

                        let fraction = min(0.995, max(0, ptsSec - trimStartSec) / durationSec)
                        onProgress(ExportProgress(
                            fraction: fraction,
                            framesCompleted: state.frameCount,
                            estimatedFrames: max(estimatedFrames, state.frameCount),
                            elapsedSeconds: CFAbsoluteTimeGetCurrent() - startTime
                        ))
                        return .success(true)
                    }

                    switch stepResult {
                    case .success(true):
                        continue
                    case .success(false):
                        state.isCompleted = true
                        context.videoInput.markAsFinished()
                        continuation.resume()
                        return
                    case .failure(let error):
                        state.isCompleted = true
                        context.videoInput.markAsFinished()
                        continuation.resume(throwing: error)
                        return
                    }
                }
            }
        }
    }

    private func pumpAudioSamples(
        context: SendableAudioPumpContext,
        cancelFlag: OSAllocatedUnfairLock<Bool>
    ) async throws {
        let queue = DispatchQueue(label: "com.veyo.mobile.export.audio", qos: .userInitiated)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let state = PumpState()

            context.audioInput.requestMediaDataWhenReady(on: queue) {
                while context.audioInput.isReadyForMoreMediaData {
                    if state.isCompleted { return }
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        state.isCompleted = true
                        context.audioInput.markAsFinished()
                        continuation.resume(throwing: MobileExportError.cancelled)
                        return
                    }

                    let outcome: Result<Bool, Error> = autoreleasepool {
                        guard context.reader.status == .reading,
                              let sampleBuffer = context.audioOutput.copyNextSampleBuffer() else {
                            return .success(false)
                        }
                        guard context.audioInput.append(sampleBuffer) else {
                            return .failure(MobileExportError.writerFailed("写入音频轨道失败。"))
                        }
                        return .success(true)
                    }

                    switch outcome {
                    case .success(true):
                        continue
                    case .success(false):
                        state.isCompleted = true
                        context.audioInput.markAsFinished()
                        continuation.resume()
                        return
                    case .failure(let error):
                        state.isCompleted = true
                        context.audioInput.markAsFinished()
                        continuation.resume(throwing: error)
                        return
                    }
                }
            }
        }
    }

    // MARK: - Rec.709 8-bit MP4 Writer Settings

    private static func videoWriterSettings(
        codec: ExportVideoCodec,
        quality: ExportVideoQuality,
        width: Int,
        height: Int,
        fps: Double
    ) -> [String: Any] {
        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]

        let bitRate = quality.targetBitrate(width: width, height: height, fps: fps, codec: codec)

        switch codec {
        case .hevc8Bit:
            return [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProperties,
                AVVideoCompressionPropertiesKey: [
                    kVTCompressionPropertyKey_ProfileLevel as String: kVTProfileLevel_HEVC_Main_AutoLevel,
                    kVTCompressionPropertyKey_RealTime as String: false,
                    kVTCompressionPropertyKey_ExpectedFrameRate as String: fps,
                    kVTCompressionPropertyKey_AverageBitRate as String: bitRate,
                    kVTCompressionPropertyKey_AllowFrameReordering as String: true,
                ],
            ]

        case .h264:
            return [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProperties,
                AVVideoCompressionPropertiesKey: [
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoAverageBitRateKey: bitRate,
                    AVVideoExpectedSourceFrameRateKey: fps,
                    AVVideoAllowFrameReorderingKey: true,
                ],
            ]
        }
    }

    // MARK: - Multi-Clip Workspace Timeline Export

    public struct WorkspaceExportSegment: @unchecked Sendable {
        public let asset: AVAsset?
        public let stillImage: CGImage?
        public let grade: MobileGradeConfiguration
        public let sourceStartSeconds: Double
        public let sourceEndSeconds: Double
        public let speed: Double
        public let volume: Double
        public let metadata: VideoClipMetadata?

        public init(
            asset: AVAsset,
            grade: MobileGradeConfiguration,
            sourceStartSeconds: Double,
            sourceEndSeconds: Double,
            speed: Double,
            volume: Double,
            metadata: VideoClipMetadata?
        ) {
            self.asset = asset
            self.stillImage = nil
            self.grade = grade
            self.sourceStartSeconds = max(0, sourceStartSeconds)
            self.sourceEndSeconds = max(self.sourceStartSeconds + 0.1, sourceEndSeconds)
            self.speed = min(max(speed, 0.25), 4.0)
            self.volume = min(max(volume, 0.0), 1.0)
            self.metadata = metadata
        }

        public init(
            stillImage: CGImage,
            durationSeconds: Double
        ) {
            self.asset = nil
            self.stillImage = stillImage
            self.grade = .default
            self.sourceStartSeconds = 0
            self.sourceEndSeconds = max(0.2, durationSeconds)
            self.speed = 1.0
            self.volume = 0.0
            self.metadata = nil
        }

        public var sourceDurationSeconds: Double {
            max(0.1, sourceEndSeconds - sourceStartSeconds)
        }

        public var timelineDurationSeconds: Double {
            max(0.1, sourceDurationSeconds / max(0.25, speed))
        }
    }

    public struct WorkspaceExportAudioSegment: @unchecked Sendable {
        public let asset: AVAsset
        public let timelineStartSeconds: Double
        public let sourceStartSeconds: Double
        public let sourceEndSeconds: Double
        public let volume: Double
        public let fadeInSeconds: Double
        public let fadeOutSeconds: Double

        public init(
            asset: AVAsset,
            timelineStartSeconds: Double = 0,
            sourceStartSeconds: Double = 0,
            sourceEndSeconds: Double,
            volume: Double = 0.85,
            fadeInSeconds: Double = 0,
            fadeOutSeconds: Double = 0
        ) {
            self.asset = asset
            self.timelineStartSeconds = max(0, timelineStartSeconds)
            self.sourceStartSeconds = max(0, sourceStartSeconds)
            self.sourceEndSeconds = max(self.sourceStartSeconds + 0.1, sourceEndSeconds)
            self.volume = min(max(volume, 0.0), 1.0)
            self.fadeInSeconds = min(max(fadeInSeconds, 0.0), 5.0)
            self.fadeOutSeconds = min(max(fadeOutSeconds, 0.0), 5.0)
        }

        public var sourceDurationSeconds: Double {
            max(0.1, sourceEndSeconds - sourceStartSeconds)
        }
    }

    /// Exports an ordered sequence of graded video and static photo segments into a single Rec.709 MP4,
    /// optionally mixing one or more background music segments and respecting master original-audio mute.
    public func exportTimeline(
        segments: [WorkspaceExportSegment],
        audioSegments: [WorkspaceExportAudioSegment] = [],
        textOverlays: [WorkspaceTextOverlayItem] = [],
        muteOriginalAudio: Bool = false,
        outputURL: URL,
        preset: ExportPreset,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws -> URL {
        guard !segments.isEmpty else {
            throw MobileExportError.invalidSource("时间线中没有可导出的素材片段。")
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }

        let baseDims: (width: Int, height: Int)
        let sourceFPS: Double
        if let firstVideoAsset = segments.compactMap(\.asset).first,
           let firstTrack = try await firstVideoAsset.loadTracks(withMediaType: .video).first {
            let (firstNaturalSize, firstTransform, firstNominalFPS) = try await firstTrack.load(
                .naturalSize,
                .preferredTransform,
                .nominalFrameRate
            )
            let firstOrientation = VideoDisplayOrientation(preferredTransform: firstTransform)
            baseDims = firstOrientation.displayDimensions(
                forWidth: max(2, Int(abs(firstNaturalSize.width).rounded())),
                height: max(2, Int(abs(firstNaturalSize.height).rounded()))
            )
            sourceFPS = (firstNominalFPS > 0 && firstNominalFPS.isFinite) ? Double(firstNominalFPS) : 30.0
        } else if let firstStill = segments.compactMap(\.stillImage).first {
            let w = max(2, (firstStill.width / 2) * 2)
            let h = max(2, (firstStill.height / 2) * 2)
            baseDims = (w, h)
            sourceFPS = 30.0
        } else {
            throw MobileExportError.invalidSource("时间线中缺少有效的视频或图片素材。")
        }

        let targetDims = preset.resolution.resolvedDimensions(
            sourceWidth: baseDims.width,
            sourceHeight: baseDims.height
        )
        let targetFPS = preset.frameRate.targetFPS.map { min(sourceFPS, $0) } ?? sourceFPS
        let totalDurationSec = max(0.1, segments.reduce(0) { $0 + $1.timelineDurationSeconds })
        let estimatedFrames = max(1, Int((totalDurationSec * targetFPS).rounded()))

        // Build stitched & mixed audio composition if audio is enabled
        var audioReader: AVAssetReader?
        var audioOutput: AVAssetReaderAudioMixOutput?
        var audioInput: AVAssetWriterInput?
        if preset.includeAudio {
            let audioComp = AVMutableComposition()
            var activeAudioTracks: [AVMutableCompositionTrack] = []
            var mixParams: [AVMutableAudioMixInputParameters] = []

            // Track 1: Original video clips' audio (skipped when master original audio is muted)
            if !muteOriginalAudio,
               let compAudioTrack = audioComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                var cursor = CMTime.zero
                let trackParams = AVMutableAudioMixInputParameters(track: compAudioTrack)
                var hasOriginalAudio = false

                for seg in segments {
                    let segTimelineDur = CMTime(seconds: seg.timelineDurationSeconds, preferredTimescale: 600)
                    let segSourceRange = CMTimeRange(
                        start: CMTime(seconds: seg.sourceStartSeconds, preferredTimescale: 600),
                        duration: CMTime(seconds: seg.sourceDurationSeconds, preferredTimescale: 600)
                    )
                    if seg.volume > 0.01,
                       let segAsset = seg.asset,
                       let srcAudio = (try? await segAsset.loadTracks(withMediaType: .audio))?.first {
                        do {
                            try compAudioTrack.insertTimeRange(segSourceRange, of: srcAudio, at: cursor)
                            if abs(seg.speed - 1.0) > 0.01 {
                                compAudioTrack.scaleTimeRange(
                                    CMTimeRange(start: cursor, duration: segSourceRange.duration),
                                    toDuration: segTimelineDur
                                )
                            }
                            trackParams.setVolume(Float(seg.volume), at: cursor)
                            hasOriginalAudio = true
                        } catch {
                            compAudioTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: segTimelineDur))
                        }
                    } else {
                        compAudioTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: segTimelineDur))
                        trackParams.setVolume(0, at: cursor)
                    }
                    cursor = CMTimeAdd(cursor, segTimelineDur)
                }

                if hasOriginalAudio {
                    activeAudioTracks.append(compAudioTrack)
                    mixParams.append(trackParams)
                } else {
                    audioComp.removeTrack(compAudioTrack)
                }
            }

            // Track 2: Background music track(s) mixed with volume + fade-in/fade-out ramps
            if !audioSegments.isEmpty,
               let bgmTrack = audioComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let bgmParams = AVMutableAudioMixInputParameters(track: bgmTrack)
                var hasBGMAudio = false

                for audioSeg in audioSegments {
                    guard audioSeg.volume > 0.01 else { continue }
                    guard audioSeg.timelineStartSeconds < totalDurationSec else { continue }
                    guard let srcTrack = (try? await audioSeg.asset.loadTracks(withMediaType: .audio))?.first else {
                        continue
                    }

                    let availableTimelineSec = max(0, totalDurationSec - audioSeg.timelineStartSeconds)
                    let clampedDurationSec = min(audioSeg.sourceDurationSeconds, availableTimelineSec)
                    guard clampedDurationSec >= 0.05 else { continue }

                    let srcRange = CMTimeRange(
                        start: CMTime(seconds: audioSeg.sourceStartSeconds, preferredTimescale: 600),
                        duration: CMTime(seconds: clampedDurationSec, preferredTimescale: 600)
                    )
                    let insertAt = CMTime(seconds: audioSeg.timelineStartSeconds, preferredTimescale: 600)

                    do {
                        try bgmTrack.insertTimeRange(srcRange, of: srcTrack, at: insertAt)
                        let vol = Float(audioSeg.volume)
                        let effFadeIn = min(audioSeg.fadeInSeconds, clampedDurationSec * 0.5)
                        let effFadeOut = min(audioSeg.fadeOutSeconds, clampedDurationSec * 0.5)

                        if effFadeIn > 0.02 {
                            let fadeInRange = CMTimeRange(
                                start: insertAt,
                                duration: CMTime(seconds: effFadeIn, preferredTimescale: 600)
                            )
                            bgmParams.setVolumeRamp(fromStartVolume: 0, toEndVolume: vol, timeRange: fadeInRange)
                        } else {
                            bgmParams.setVolume(vol, at: insertAt)
                        }

                        if effFadeOut > 0.02 {
                            let fadeOutStart = CMTime(
                                seconds: audioSeg.timelineStartSeconds + clampedDurationSec - effFadeOut,
                                preferredTimescale: 600
                            )
                            let fadeOutRange = CMTimeRange(
                                start: fadeOutStart,
                                duration: CMTime(seconds: effFadeOut, preferredTimescale: 600)
                            )
                            bgmParams.setVolumeRamp(fromStartVolume: vol, toEndVolume: 0, timeRange: fadeOutRange)
                        }
                        hasBGMAudio = true
                    } catch {
                        continue
                    }
                }

                if hasBGMAudio {
                    activeAudioTracks.append(bgmTrack)
                    mixParams.append(bgmParams)
                } else {
                    audioComp.removeTrack(bgmTrack)
                }
            }

            if !activeAudioTracks.isEmpty {
                let audioMix = AVMutableAudioMix()
                audioMix.inputParameters = mixParams
                let pcmSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: Self.audioSampleRate,
                    AVNumberOfChannelsKey: Self.audioChannelCount,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
                if let aReader = try? AVAssetReader(asset: audioComp) {
                    let aOut = AVAssetReaderAudioMixOutput(audioTracks: activeAudioTracks, audioSettings: pcmSettings)
                    aOut.audioMix = audioMix
                    aOut.alwaysCopiesSampleData = false
                    let aacSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: Self.audioSampleRate,
                        AVNumberOfChannelsKey: Self.audioChannelCount,
                        AVEncoderBitRateKey: Self.audioBitRate,
                    ]
                    let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
                    aIn.expectsMediaDataInRealTime = false
                    if aReader.canAdd(aOut) {
                        aReader.add(aOut)
                        audioReader = aReader
                        audioOutput = aOut
                        audioInput = aIn
                    }
                }
            }
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw MobileExportError.writerFailed(error.localizedDescription)
        }

        let videoWriteSettings = Self.videoWriterSettings(
            codec: preset.codec,
            quality: preset.quality,
            width: targetDims.width,
            height: targetDims.height,
            fps: targetFPS
        )
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriteSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw MobileExportError.writerFailed("无法创建硬件视频编码输入。")
        }
        writer.add(videoInput)

        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: targetDims.width,
            kCVPixelBufferHeightKey as String: targetDims.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: adaptorAttributes
        )

        if let audioInput, writer.canAdd(audioInput) {
            writer.add(audioInput)
        } else {
            audioReader = nil
            audioOutput = nil
            audioInput = nil
        }

        var exportCache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &exportCache)
        guard cacheStatus == kCVReturnSuccess, let exportCache else {
            throw VideoEngineError.textureCacheCreationFailed(cacheStatus)
        }

        guard writer.startWriting() else {
            throw MobileExportError.writerFailed(writer.error?.localizedDescription ?? "AVAssetWriter 启动失败。")
        }
        writer.startSession(atSourceTime: .zero)

        if let audioReader, !audioReader.startReading() {
            audioOutput = nil
            audioInput?.markAsFinished()
            audioInput = nil
        }

        let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let startTime = CFAbsoluteTimeGetCurrent()
        let videoBox = SendableTimelineVideoWriterBox(videoInput: videoInput, adaptor: adaptor, cache: exportCache)
        let audioBox: SendableTimelineAudioBox? = (audioReader != nil && audioOutput != nil && audioInput != nil)
            ? SendableTimelineAudioBox(reader: audioReader!, output: audioOutput!, input: audioInput!)
            : nil
        let writerCancelBox = SendableTimelineCancelBox(writer: writer, audioReader: audioReader)

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await self.pumpTimelineVideoSegments(
                        segments: segments,
                        textOverlays: textOverlays,
                        writerBox: videoBox,
                        targetDims: targetDims,
                        targetFPS: targetFPS,
                        totalDurationSec: totalDurationSec,
                        estimatedFrames: estimatedFrames,
                        startTime: startTime,
                        cancelFlag: cancelFlag,
                        onProgress: onProgress
                    )
                }

                if let audioBox {
                    group.addTask {
                        try await self.pumpTimelineAudioSamples(
                            context: audioBox,
                            cancelFlag: cancelFlag
                        )
                    }
                }

                try await group.waitForAll()
            }

            if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                writer.cancelWriting()
                audioReader?.cancelReading()
                try? fm.removeItem(at: outputURL)
                CVMetalTextureCacheFlush(exportCache, 0)
                throw MobileExportError.cancelled
            }

            await writer.finishWriting()
            CVMetalTextureCacheFlush(exportCache, 0)

            if writer.status == .failed {
                try? fm.removeItem(at: outputURL)
                throw MobileExportError.writerFailed(writer.error?.localizedDescription ?? "封装时间线 MP4 失败。")
            }

            onProgress(ExportProgress(
                fraction: 1.0,
                framesCompleted: estimatedFrames,
                estimatedFrames: estimatedFrames,
                elapsedSeconds: CFAbsoluteTimeGetCurrent() - startTime
            ))
            return outputURL
        } onCancel: {
            cancelFlag.withLock { $0 = true }
            writerCancelBox.audioReader?.cancelReading()
            writerCancelBox.writer.cancelWriting()
        }
    }

    private struct SendableTimelineVideoWriterBox: @unchecked Sendable {
        let videoInput: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let cache: CVMetalTextureCache
    }

    private struct SendableTimelineAudioBox: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderAudioMixOutput
        let input: AVAssetWriterInput
    }

    private struct SendableTimelineCancelBox: @unchecked Sendable {
        let writer: AVAssetWriter
        let audioReader: AVAssetReader?
    }

    private static func drawStillImage(_ cgImage: CGImage, into pixelBuffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let imgW = CGFloat(max(1, cgImage.width))
        let imgH = CGFloat(max(1, cgImage.height))
        let canvasW = CGFloat(width)
        let canvasH = CGFloat(height)
        let scale = min(canvasW / imgW, canvasH / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: (canvasW - drawW) * 0.5,
            y: (canvasH - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: drawRect)
    }

    private static func parseHexColor(_ hex: String) -> CGColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0xFFFFFF
        if cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&rgb) {
            let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
            let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
            let b = CGFloat(rgb & 0xFF) / 255.0
            return CGColor(red: r, green: g, blue: b, alpha: 1.0)
        }
        return CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    }

    private static func drawTextOverlays(
        _ overlays: [WorkspaceTextOverlayItem],
        into pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int
    ) {
        guard !overlays.isEmpty else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return }

        let canvasW = CGFloat(width)
        let canvasH = CGFloat(height)
        let scaleFactor = canvasH / 1080.0

        for overlay in overlays {
            let trimmed = overlay.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let fontSize = max(14.0, CGFloat(overlay.fontSize) * scaleFactor)
            let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
            let textColor = parseHexColor(overlay.colorHex)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
                NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): textColor,
            ]
            let attrStr = NSAttributedString(string: trimmed, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let lineHeight = ascent + descent

            // CoreGraphics origin is bottom-left; normalizedY is top-down (0 = top, 1 = bottom)
            let centerY = canvasH * (1.0 - CGFloat(overlay.normalizedY))
            let originX = (canvasW - lineWidth) * 0.5
            let baselineY = centerY - lineHeight * 0.5 + descent

            ctx.saveGState()
            if overlay.hasBackground {
                let padX = fontSize * 0.48
                let padY = fontSize * 0.24
                let bgRect = CGRect(
                    x: originX - padX,
                    y: centerY - lineHeight * 0.5 - padY,
                    width: lineWidth + padX * 2,
                    height: lineHeight + padY * 2
                )
                let radius = min(bgRect.height * 0.35, 16 * scaleFactor)
                let pillPath = CGPath(roundedRect: bgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.58))
                ctx.addPath(pillPath)
                ctx.fillPath()
            } else {
                ctx.setShadow(offset: CGSize(width: 0, height: -2 * scaleFactor), blur: 4 * scaleFactor, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.78))
            }
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: originX, y: baselineY)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    private func pumpTimelineVideoSegments(
        segments: [WorkspaceExportSegment],
        textOverlays: [WorkspaceTextOverlayItem],
        writerBox: SendableTimelineVideoWriterBox,
        targetDims: (width: Int, height: Int),
        targetFPS: Double,
        totalDurationSec: Double,
        estimatedFrames: Int,
        startTime: CFAbsoluteTime,
        cancelFlag: OSAllocatedUnfairLock<Bool>,
        onProgress: @escaping @Sendable (ExportProgress) -> Void
    ) async throws {
        defer {
            writerBox.videoInput.markAsFinished()
        }

        var timelineCursorSec: Double = 0
        var lastAppendedSec: Double = -1.0
        var totalFramesWritten = 0

        for segment in segments {
            if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                throw MobileExportError.cancelled
            }

            if let stillImage = segment.stillImage {
                guard let pool = writerBox.adaptor.pixelBufferPool else {
                    throw MobileExportError.pixelBufferPoolUnavailable
                }
                var stillPB: CVPixelBuffer?
                let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &stillPB)
                guard poolStatus == kCVReturnSuccess, let stillPB else {
                    throw MobileExportError.pixelBufferPoolUnavailable
                }
                Self.drawStillImage(stillImage, into: stillPB, width: targetDims.width, height: targetDims.height)

                let safeFPS = max(1.0, targetFPS)
                let frameCount = max(1, Int((segment.timelineDurationSeconds * safeFPS).rounded()))
                for frameIdx in 0..<frameCount {
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        throw MobileExportError.cancelled
                    }
                    while !writerBox.videoInput.isReadyForMoreMediaData {
                        if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                            throw MobileExportError.cancelled
                        }
                        try await Task.sleep(for: .milliseconds(4))
                    }
                    var mappedSec = timelineCursorSec + (Double(frameIdx) / safeFPS)
                    if mappedSec <= lastAppendedSec + 0.001 {
                        mappedSec = lastAppendedSec + 0.002
                    }
                    let activeTexts = textOverlays.filter {
                        !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && mappedSec >= $0.startSeconds
                            && mappedSec <= $0.endSeconds
                    }
                    let frameBufferToAppend: CVPixelBuffer
                    if !activeTexts.isEmpty {
                        var overlayPB: CVPixelBuffer?
                        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &overlayPB)
                        guard status == kCVReturnSuccess, let overlayPB else {
                            throw MobileExportError.pixelBufferPoolUnavailable
                        }
                        Self.drawStillImage(stillImage, into: overlayPB, width: targetDims.width, height: targetDims.height)
                        Self.drawTextOverlays(activeTexts, into: overlayPB, width: targetDims.width, height: targetDims.height)
                        frameBufferToAppend = overlayPB
                    } else {
                        frameBufferToAppend = stillPB
                    }
                    let outPTS = CMTime(seconds: mappedSec, preferredTimescale: 600)
                    guard writerBox.adaptor.append(frameBufferToAppend, withPresentationTime: outPTS) else {
                        throw MobileExportError.writerFailed("写入时间线静态图片帧失败。")
                    }
                    lastAppendedSec = mappedSec
                    totalFramesWritten += 1
                    let fraction = min(0.995, max(0, mappedSec / totalDurationSec))
                    onProgress(ExportProgress(
                        fraction: fraction,
                        framesCompleted: totalFramesWritten,
                        estimatedFrames: estimatedFrames,
                        elapsedSeconds: CFAbsoluteTimeGetCurrent() - startTime
                    ))
                }
                timelineCursorSec += segment.timelineDurationSeconds
                continue
            }

            guard let segAsset = segment.asset,
                  let videoTrack = try await segAsset.loadTracks(withMediaType: .video).first else {
                timelineCursorSec += segment.timelineDurationSeconds
                continue
            }
            let preferredTransform = try await videoTrack.load(.preferredTransform)
            let orientation = VideoDisplayOrientation(preferredTransform: preferredTransform)

            let reader = try AVAssetReader(asset: segAsset)
            let segStartCM = CMTime(seconds: segment.sourceStartSeconds, preferredTimescale: 600)
            let segDurCM = CMTime(seconds: segment.sourceDurationSeconds, preferredTimescale: 600)
            reader.timeRange = CMTimeRange(start: segStartCM, duration: segDurCM)

            let readerSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: AVFoundationFrameDecoder.preferredReaderPixelFormats(for: segment.metadata),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
            videoOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(videoOutput) else {
                throw MobileExportError.readerFailed("无法附加时间线片段解码输出。")
            }
            reader.add(videoOutput)

            guard reader.startReading() else {
                throw MobileExportError.readerFailed(reader.error?.localizedDescription ?? "无法读取时间线视频片段。")
            }

            let segSpeed = max(0.25, segment.speed)
            while reader.status == .reading {
                if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                    reader.cancelReading()
                    throw MobileExportError.cancelled
                }

                while !writerBox.videoInput.isReadyForMoreMediaData {
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        reader.cancelReading()
                        throw MobileExportError.cancelled
                    }
                    try await Task.sleep(for: .milliseconds(4))
                }

                let shouldContinue: Bool = try autoreleasepool {
                    guard let sampleBuffer = videoOutput.copyNextSampleBuffer() else {
                        return false
                    }
                    guard let inputPB = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return true
                    }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    if pts < segStartCM {
                        return true
                    }
                    let rawSourceSec = pts.seconds.isFinite ? max(segment.sourceStartSeconds, pts.seconds) : segment.sourceStartSeconds
                    let localTimelineSec = (rawSourceSec - segment.sourceStartSeconds) / segSpeed
                    var mappedSec = timelineCursorSec + localTimelineSec
                    if mappedSec <= lastAppendedSec + 0.001 {
                        mappedSec = lastAppendedSec + 0.002
                    }

                    guard let pool = writerBox.adaptor.pixelBufferPool else {
                        throw MobileExportError.pixelBufferPoolUnavailable
                    }
                    var outputPB: CVPixelBuffer?
                    let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outputPB)
                    guard poolStatus == kCVReturnSuccess, let outputPB else {
                        throw MobileExportError.pixelBufferPoolUnavailable
                    }

                    try self.renderer.renderPixelBuffer(
                        inputPB,
                        into: outputPB,
                        outputMetalFormat: .bgra8Unorm,
                        grade: segment.grade,
                        orientation: orientation,
                        clampUnormOutput: true,
                        textureCache: writerBox.cache
                    )

                    if !textOverlays.isEmpty {
                        let activeTexts = textOverlays.filter {
                            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && mappedSec >= $0.startSeconds
                                && mappedSec <= $0.endSeconds
                        }
                        if !activeTexts.isEmpty {
                            Self.drawTextOverlays(activeTexts, into: outputPB, width: targetDims.width, height: targetDims.height)
                        }
                    }

                    let outPTS = CMTime(seconds: mappedSec, preferredTimescale: 600)
                    guard writerBox.adaptor.append(outputPB, withPresentationTime: outPTS) else {
                        throw MobileExportError.writerFailed("写入时间线编码帧失败。")
                    }

                    lastAppendedSec = mappedSec
                    totalFramesWritten += 1
                    if totalFramesWritten % Self.cacheFlushIntervalFrames == 0 {
                        CVMetalTextureCacheFlush(writerBox.cache, 0)
                    }

                    let fraction = min(0.995, max(0, mappedSec / totalDurationSec))
                    onProgress(ExportProgress(
                        fraction: fraction,
                        framesCompleted: totalFramesWritten,
                        estimatedFrames: max(estimatedFrames, totalFramesWritten),
                        elapsedSeconds: CFAbsoluteTimeGetCurrent() - startTime
                    ))
                    return true
                }

                if !shouldContinue {
                    break
                }
            }

            if reader.status == .failed {
                throw MobileExportError.readerFailed(reader.error?.localizedDescription ?? "读取时间线片段失败。")
            }
            timelineCursorSec += segment.timelineDurationSeconds
        }
    }

    private func pumpTimelineAudioSamples(
        context: SendableTimelineAudioBox,
        cancelFlag: OSAllocatedUnfairLock<Bool>
    ) async throws {
        let queue = DispatchQueue(label: "com.veyo.mobile.export.timeline.audio", qos: .userInitiated)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let state = PumpState()

            context.input.requestMediaDataWhenReady(on: queue) {
                while context.input.isReadyForMoreMediaData {
                    if state.isCompleted { return }
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        state.isCompleted = true
                        context.input.markAsFinished()
                        continuation.resume(throwing: MobileExportError.cancelled)
                        return
                    }

                    let outcome: Result<Bool, Error> = autoreleasepool {
                        guard context.reader.status == .reading,
                              let sampleBuffer = context.output.copyNextSampleBuffer() else {
                            return .success(false)
                        }
                        guard context.input.append(sampleBuffer) else {
                            return .failure(MobileExportError.writerFailed("写入时间线音频轨道失败。"))
                        }
                        return .success(true)
                    }

                    switch outcome {
                    case .success(true):
                        continue
                    case .success(false):
                        state.isCompleted = true
                        context.input.markAsFinished()
                        continuation.resume()
                        return
                    case .failure(let error):
                        state.isCompleted = true
                        context.input.markAsFinished()
                        continuation.resume(throwing: error)
                        return
                    }
                }
            }
        }
    }
}
