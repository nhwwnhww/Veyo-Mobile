@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import simd
import VideoToolbox

/// Synthesizes a 10-bit HEVC Main10 + 48 kHz stereo AAC Canon Log 3 test clip
/// on-device for offline darkroom simulation and A18 Pro hardware pipeline testing.
public enum SampleClipGenerator {
    public enum GeneratorError: LocalizedError, Sendable {
        case writerSetupFailed(String)
        case encodingFailed(String)

        public var errorDescription: String? {
            switch self {
            case .writerSetupFailed(let msg): "无法创建测试样片编码器：\(msg)"
            case .encodingFailed(let msg): "生成测试样片失败：\(msg)"
            }
        }
    }

    public static func generateCanonLog3TestClip(
        outputURL: URL,
        width: Int = 1920,
        height: Int = 1080,
        frameCount: Int = 48,
        fps: Double = 24.0
    ) async throws -> URL {
        let safeW = max(64, width - (width % 2))
        let safeH = max(64, height - (height % 2))
        let safeFrames = max(2, frameCount)
        let safeFPS = max(1.0, fps)

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw GeneratorError.writerSetupFailed(error.localizedDescription)
        }

        let makeItem = AVMutableMetadataItem()
        makeItem.identifier = .commonIdentifierMake
        makeItem.value = "Canon" as NSString

        let modelItem = AVMutableMetadataItem()
        modelItem.identifier = .commonIdentifierModel
        modelItem.value = "Canon EOS R6 V" as NSString

        let descItem = AVMutableMetadataItem()
        descItem.identifier = .commonIdentifierDescription
        descItem.value = "CanonLog3" as NSString

        writer.metadata = [makeItem, modelItem, descItem]

        let bitRate = max(8_000_000, Int(Double(safeW * safeH) * safeFPS * 0.14))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: safeW,
            AVVideoHeightKey: safeH,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                kVTCompressionPropertyKey_ProfileLevel as String: kVTProfileLevel_HEVC_Main10_AutoLevel,
                kVTCompressionPropertyKey_RealTime as String: false,
                kVTCompressionPropertyKey_ExpectedFrameRate as String: safeFPS,
                kVTCompressionPropertyKey_AverageBitRate as String: bitRate,
            ],
        ]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw GeneratorError.writerSetupFailed("无法添加 HEVC Main10 视频输入。")
        }
        writer.add(videoInput)

        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: safeW,
            kCVPixelBufferHeightKey as String: safeH,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: adaptorAttrs
        )

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false
        if writer.canAdd(audioInput) {
            writer.add(audioInput)
        }

        guard writer.startWriting() else {
            throw GeneratorError.writerSetupFailed(writer.error?.localizedDescription ?? "AVAssetWriter 启动失败。")
        }
        writer.startSession(atSourceTime: .zero)

        let timescale: Int32 = 600
        let frameDuration = CMTime(value: Int64((Double(timescale) / safeFPS).rounded()), timescale: timescale)

        // Write video frames with per-frame autoreleasepool for low memory footprint.
        try await writeVideoFrames(
            videoInput: videoInput,
            adaptor: adaptor,
            width: safeW,
            height: safeH,
            frameCount: safeFrames,
            frameDuration: frameDuration
        )

        // Write matching duration quiet stereo AAC audio track.
        let totalDurationSec = Double(safeFrames) * frameDuration.seconds
        try await writeAudioTrack(audioInput: audioInput, durationSeconds: totalDurationSec)

        await writer.finishWriting()
        if writer.status == .failed {
            throw GeneratorError.encodingFailed(writer.error?.localizedDescription ?? "写入完成失败。")
        }
        return outputURL
    }

    // MARK: - Video Frame Synthesis

    private struct VideoWriteBox: @unchecked Sendable {
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }

    private final class IndexState: @unchecked Sendable {
        var index = 0
        var done = false
    }

    private static func writeVideoFrames(
        videoInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        width: Int,
        height: Int,
        frameCount: Int,
        frameDuration: CMTime
    ) async throws {
        let box = VideoWriteBox(input: videoInput, adaptor: adaptor)
        let queue = DispatchQueue(label: "com.veyo.mobile.samplegen.video", qos: .userInitiated)
        let state = IndexState()

        // Precompute Cinema Gamut -> Rec.709 inverse (Rec.709 linear -> Cinema Gamut linear)
        let rec709ToCinema = ColorScience.gamutMatrix(
            from: ColorScience.rec709Primaries,
            to: ColorScience.cinemaGamutPrimaries
        )

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.input.requestMediaDataWhenReady(on: queue) {
                while box.input.isReadyForMoreMediaData {
                    if state.done { return }
                    if state.index >= frameCount {
                        state.done = true
                        box.input.markAsFinished()
                        continuation.resume()
                        return
                    }

                    let result: Result<Void, Error> = autoreleasepool {
                        guard let pool = box.adaptor.pixelBufferPool else {
                            return .failure(GeneratorError.encodingFailed("视频像素缓冲池不可用。"))
                        }
                        var pb: CVPixelBuffer?
                        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
                        guard status == kCVReturnSuccess, let pb else {
                            return .failure(GeneratorError.encodingFailed("创建 10-bit 像素缓冲区失败。"))
                        }

                        fillCanonLog3Pattern(
                            pixelBuffer: pb,
                            width: width,
                            height: height,
                            frameIndex: state.index,
                            totalFrames: frameCount,
                            rec709ToCinema: rec709ToCinema
                        )

                        let pts = CMTimeMultiply(frameDuration, multiplier: Int32(state.index))
                        guard box.adaptor.append(pb, withPresentationTime: pts) else {
                            return .failure(GeneratorError.encodingFailed("追加视频帧失败。"))
                        }
                        state.index += 1
                        return .success(())
                    }

                    if case .failure(let err) = result {
                        state.done = true
                        box.input.markAsFinished()
                        continuation.resume(throwing: err)
                        return
                    }
                }
            }
        }
    }

    private static func fillCanonLog3Pattern(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        frameIndex: Int,
        totalFrames: Int,
        rec709ToCinema: simd_double3x3
    ) {
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)!
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)

        // Precompute 8 color patches in C-Log3 YCbCr 10-bit code values (MSB-aligned in UInt16):
        // Mid Grey, Skin Tone, Red, Orange/Gold, Green, Cyan, Blue, Deep Shadow
        let linearPatches: [SIMD3<Double>] = [
            SIMD3(0.18, 0.18, 0.18), // 18% Middle Grey
            SIMD3(0.42, 0.24, 0.17), // Warm Skin Tone
            SIMD3(0.55, 0.09, 0.08), // Red
            SIMD3(0.62, 0.40, 0.08), // Amber / Gold
            SIMD3(0.10, 0.52, 0.14), // Foliage Green
            SIMD3(0.11, 0.44, 0.56), // Cyan / Sky
            SIMD3(0.08, 0.16, 0.62), // Cobalt Blue
            SIMD3(0.03, 0.03, 0.03), // Deep Shadow
        ]
        let patchYCbCr = linearPatches.map { linearRec709 -> (y: UInt16, cb: UInt16, cr: UInt16) in
            let cinemaLin = rec709ToCinema * linearRec709
            let logRGB = SIMD3(
                ColorScience.CanonLog3.encode(cinemaLin.x),
                ColorScience.CanonLog3.encode(cinemaLin.y),
                ColorScience.CanonLog3.encode(cinemaLin.z)
            )
            return rgbTo10BitLegalYCbCrMSB(logRGB)
        }

        // Precompute horizontal ramp (0.0 -> 3.0 scene linear) for highlight roll-off inspection.
        let rampSamples = (0..<width).map { x -> (y: UInt16, cb: UInt16, cr: UInt16) in
            let u = Double(x) / Double(max(1, width - 1))
            let sceneLinear = pow(u, 1.8) * 3.0
            let logVal = ColorScience.CanonLog3.encode(sceneLinear)
            return rgbTo10BitLegalYCbCrMSB(SIMD3(repeating: logVal))
        }

        let phase = Double(frameIndex) / Double(max(1, totalFrames))
        let markerX = Int(phase * Double(width - 1))
        let markerWidth = max(8, width / 48)
        let bgYCbCr = patchYCbCr[0]
        let whiteLog = rgbTo10BitLegalYCbCrMSB(SIMD3(repeating: ColorScience.CanonLog3.encode(0.9)))

        let bandTop = height / 6
        let bandBottom = (height * 3) / 5
        let rampTop = (height * 2) / 3
        let rampBottom = (height * 5) / 6

        for row in 0..<height {
            let yRowPtr = yBase.advanced(by: row * yStride).assumingMemoryBound(to: UInt16.self)
            let isBand = row >= bandTop && row < bandBottom
            let isRamp = row >= rampTop && row < rampBottom

            if isRamp {
                for col in 0..<width {
                    if abs(col - markerX) <= markerWidth / 2 {
                        yRowPtr[col] = whiteLog.y
                    } else {
                        yRowPtr[col] = rampSamples[col].y
                    }
                }
            } else if isBand {
                for col in 0..<width {
                    let patchIdx = min(patchYCbCr.count - 1, (col * patchYCbCr.count) / width)
                    yRowPtr[col] = patchYCbCr[patchIdx].y
                }
            } else {
                for col in 0..<width {
                    yRowPtr[col] = bgYCbCr.y
                }
            }

            if row % 2 == 0 {
                let uvRow = row / 2
                let uvRowPtr = uvBase.advanced(by: uvRow * uvStride).assumingMemoryBound(to: UInt16.self)
                let halfW = width / 2
                if isRamp {
                    for col2 in 0..<halfW {
                        let col = col2 * 2
                        let sample = abs(col - markerX) <= markerWidth / 2 ? whiteLog : rampSamples[col]
                        uvRowPtr[col2 * 2] = sample.cb
                        uvRowPtr[col2 * 2 + 1] = sample.cr
                    }
                } else if isBand {
                    for col2 in 0..<halfW {
                        let col = col2 * 2
                        let patchIdx = min(patchYCbCr.count - 1, (col * patchYCbCr.count) / width)
                        uvRowPtr[col2 * 2] = patchYCbCr[patchIdx].cb
                        uvRowPtr[col2 * 2 + 1] = patchYCbCr[patchIdx].cr
                    }
                } else {
                    for col2 in 0..<halfW {
                        uvRowPtr[col2 * 2] = bgYCbCr.cb
                        uvRowPtr[col2 * 2 + 1] = bgYCbCr.cr
                    }
                }
            }
        }
    }

    private static func rgbTo10BitLegalYCbCrMSB(_ rgb: SIMD3<Double>) -> (y: UInt16, cb: UInt16, cr: UInt16) {
        let r = min(max(rgb.x, 0.0), 1.0)
        let g = min(max(rgb.y, 0.0), 1.0)
        let b = min(max(rgb.z, 0.0), 1.0)
        // Rec.709 YCbCr equations
        let yPrime = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let cb = (b - yPrime) / (2.0 * (1.0 - 0.0722))
        let cr = (r - yPrime) / (2.0 * (1.0 - 0.2126))

        let yCode = UInt16(min(940, max(64, Int((64.0 + 876.0 * yPrime).rounded()))))
        let cbCode = UInt16(min(960, max(64, Int((512.0 + 896.0 * cb).rounded()))))
        let crCode = UInt16(min(960, max(64, Int((512.0 + 896.0 * cr).rounded()))))
        return (yCode << 6, cbCode << 6, crCode << 6)
    }

    // MARK: - Quiet Stereo AAC Audio Synthesis

    private struct AudioWriteBox: @unchecked Sendable {
        let input: AVAssetWriterInput
    }

    private static func writeAudioTrack(
        audioInput: AVAssetWriterInput,
        durationSeconds: Double
    ) async throws {
        let sampleRate = 48_000
        let totalSamples = max(1024, Int((durationSeconds * Double(sampleRate)).rounded()))
        let chunkFrames = 1024

        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard let formatDesc else { return }

        let box = AudioWriteBox(input: audioInput)
        let queue = DispatchQueue(label: "com.veyo.mobile.samplegen.audio", qos: .userInitiated)
        let state = IndexState()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.input.requestMediaDataWhenReady(on: queue) {
                while box.input.isReadyForMoreMediaData {
                    if state.done { return }
                    if state.index >= totalSamples {
                        state.done = true
                        box.input.markAsFinished()
                        continuation.resume()
                        return
                    }

                    let remaining = totalSamples - state.index
                    let count = min(chunkFrames, remaining)
                    let byteCount = count * 4
                    var blockBuffer: CMBlockBuffer?
                    CMBlockBufferCreateWithMemoryBlock(
                        allocator: kCFAllocatorDefault,
                        memoryBlock: nil,
                        blockLength: byteCount,
                        blockAllocator: kCFAllocatorDefault,
                        customBlockSource: nil,
                        offsetToData: 0,
                        dataLength: byteCount,
                        flags: kCMBlockBufferAssureMemoryNowFlag,
                        blockBufferOut: &blockBuffer
                    )
                    guard let blockBuffer else {
                        state.done = true
                        box.input.markAsFinished()
                        continuation.resume()
                        return
                    }

                    var dataPtr: UnsafeMutablePointer<Int8>?
                    CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &dataPtr)
                    if let dataPtr {
                        let int16Ptr = UnsafeMutableRawPointer(dataPtr).assumingMemoryBound(to: Int16.self)
                        for i in 0..<count {
                            let t = Double(state.index + i) / Double(sampleRate)
                            let amp = Int16(sin(2.0 * .pi * 440.0 * t) * 1200.0)
                            int16Ptr[i * 2] = amp
                            int16Ptr[i * 2 + 1] = amp
                        }
                    }

                    let pts = CMTime(value: Int64(state.index), timescale: Int32(sampleRate))
                    var sampleBuffer: CMSampleBuffer?
                    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                        allocator: kCFAllocatorDefault,
                        dataBuffer: blockBuffer,
                        formatDescription: formatDesc,
                        sampleCount: count,
                        presentationTimeStamp: pts,
                        packetDescriptions: nil,
                        sampleBufferOut: &sampleBuffer
                    )
                    if let sampleBuffer, box.input.append(sampleBuffer) {
                        state.index += count
                    } else {
                        state.done = true
                        box.input.markAsFinished()
                        continuation.resume()
                        return
                    }
                }
            }
        }
    }
}
