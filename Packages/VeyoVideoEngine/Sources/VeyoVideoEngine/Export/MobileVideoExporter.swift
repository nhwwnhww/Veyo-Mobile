@preconcurrency import AVFoundation
import CoreMedia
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

        guard writer.startWriting() else {
            throw MobileExportError.writerFailed(writer.error?.localizedDescription ?? "AVAssetWriter 启动失败。")
        }
        writer.startSession(atSourceTime: .zero)

        guard reader.startReading() else {
            writer.cancelWriting()
            try? fm.removeItem(at: outputURL)
            throw MobileExportError.readerFailed(reader.error?.localizedDescription ?? "AVAssetReader 启动失败。")
        }

        let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let estimatedFrames = max(1, Int((durationSec * targetFPS).rounded()))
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
                        durationSec: durationSec,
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
                        let safePTS = pts >= .zero ? pts : .zero
                        let ptsSec = safePTS.seconds.isFinite ? max(0, safePTS.seconds) : 0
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

                        let fraction = min(0.995, ptsSec / durationSec)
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
}
