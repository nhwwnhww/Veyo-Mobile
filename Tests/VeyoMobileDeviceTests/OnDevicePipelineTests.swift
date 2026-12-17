@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Metal
import simd
import VeyoMobileCore
import VeyoVideoEngine
import XCTest

final class OnDevicePipelineTests: XCTestCase {
    func testA18ProMetalZeroCopy10Bit422GradingParity() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            XCTFail("A18 Pro Metal device unavailable")
            return
        }
        let renderer = try MobileVideoMetalRenderer(device: device)

        // 1. C-Log3 -> Rec.709
        let greyCLog3 = ColorScience.CanonLog3.encode(0.18)
        let pb3 = try make10Bit422PixelBuffer(lumaNormalized: greyCLog3)
        let grade3 = MobileGradeConfiguration(
            inputProfile: .canonLog3ToRec709,
            toneMapping: .softRollOff,
            basic: BasicGradeSettings(exposure: 0.35, contrast: 15, highlights: -12, shadows: 10, temperature: 6, tint: -3, saturation: 12)
        )
        let tex3 = try renderer.gradePixelBufferOffscreen(pb3, grade: grade3)
        let gpuRGB3 = readTopLeftRGBA16F(from: tex3)

        let q = VideoPixelFormatDescriptor.descriptor(for: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)!.quantization
        let yCode3 = ((Float(greyCLog3) * 1023.0) - Float(q.lumaOffset)) / Float(q.lumaRange)
        let cpuRGB3 = ColorScience.evaluateGrade(
            rgbPrime: SIMD3<Double>(repeating: Double(yCode3)),
            quantization: q,
            grade: grade3
        )
        XCTAssertEqual(Double(gpuRGB3.x), cpuRGB3.x, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB3.y), cpuRGB3.y, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB3.z), cpuRGB3.z, accuracy: 0.005)

        // 2. C-Log2 -> Rec.709
        let greyCLog2 = ColorScience.CanonLog2.encode(0.18)
        let pb2 = try make10Bit422PixelBuffer(lumaNormalized: greyCLog2)
        let grade2 = MobileGradeConfiguration(
            inputProfile: .canonLog2ToRec709,
            toneMapping: .softRollOff,
            basic: BasicGradeSettings(exposure: -0.2, contrast: 8, saturation: 5)
        )
        let tex2 = try renderer.gradePixelBufferOffscreen(pb2, grade: grade2)
        let gpuRGB2 = readTopLeftRGBA16F(from: tex2)
        let yCode2 = ((Float(greyCLog2) * 1023.0) - Float(q.lumaOffset)) / Float(q.lumaRange)
        let cpuRGB2 = ColorScience.evaluateGrade(
            rgbPrime: SIMD3<Double>(repeating: Double(yCode2)),
            quantization: q,
            grade: grade2
        )
        XCTAssertEqual(Double(gpuRGB2.x), cpuRGB2.x, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB2.y), cpuRGB2.y, accuracy: 0.005)
        XCTAssertEqual(Double(gpuRGB2.z), cpuRGB2.z, accuracy: 0.005)
    }

    @MainActor
    func testA18ProEndToEnd4K10BitDecodeGradeAndMP4Export() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("veyo_device_4k_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceURL = tempDir.appendingPathComponent("MVI_0001_CLOG3.MP4")
        _ = try await SampleClipGenerator.generateCanonLog3TestClip(
            outputURL: sourceURL,
            width: 3840,
            height: 2160,
            frameCount: 24,
            fps: 24.0
        )

        let importResult = try await ClipImportCoordinator.open(url: sourceURL)
        guard case .playableVideo(let decoder, let initialFrame, let suggestedProfile) = importResult else {
            XCTFail("Expected playableVideo for synthesized 4K 10-bit HEVC clip")
            return
        }
        defer { decoder.close() }

        XCTAssertEqual(decoder.metadata.pixelWidth, 3840)
        XCTAssertEqual(decoder.metadata.pixelHeight, 2160)
        XCTAssertEqual(decoder.metadata.bitDepth, 10)
        XCTAssertEqual(suggestedProfile, .canonLog3ToRec709)
        XCTAssertNotNil(initialFrame)

        await decoder.seek(to: 0.5, accurate: true)

        let renderer = try MobileVideoMetalRenderer()
        let exporter = MobileVideoExporter(renderer: renderer)
        let grade = MobileGradeConfiguration(
            inputProfile: .canonLog3ToRec709,
            toneMapping: .softRollOff,
            basic: BasicGradeSettings(exposure: 0.2, contrast: 10, saturation: 6)
        )

        // 1. Export 4K HEVC 8-bit Rec.709 MP4
        let out4K = tempDir.appendingPathComponent("Export_4K_HEVC.mp4")
        let hevcStart = CFAbsoluteTimeGetCurrent()
        _ = try await exporter.export(
            sourceURL: sourceURL,
            outputURL: out4K,
            grade: grade,
            preset: ExportPreset(codec: .hevc8Bit, resolution: .uhd4K),
            metadata: decoder.metadata
        ) { _ in }
        let hevcElapsed = CFAbsoluteTimeGetCurrent() - hevcStart
        print("[VeyoDeviceTest] 4K 10-bit -> 4K HEVC Rec.709 export elapsed: \(String(format: "%.3f", hevcElapsed))s")

        try await assertValidRec709MP4(url: out4K, expectedWidth: 3840, expectedHeight: 2160)

        // 2. Export 1080p H.264 Rec.709 MP4
        let out1080 = tempDir.appendingPathComponent("Export_1080p_H264.mp4")
        let h264Start = CFAbsoluteTimeGetCurrent()
        _ = try await exporter.export(
            sourceURL: sourceURL,
            outputURL: out1080,
            grade: grade,
            preset: ExportPreset(codec: .h264, resolution: .hd1080p),
            metadata: decoder.metadata
        ) { _ in }
        let h264Elapsed = CFAbsoluteTimeGetCurrent() - h264Start
        print("[VeyoDeviceTest] 4K 10-bit -> 1080p H.264 Rec.709 export elapsed: \(String(format: "%.3f", h264Elapsed))s")

        try await assertValidRec709MP4(url: out1080, expectedWidth: 1920, expectedHeight: 1080)
    }

    @MainActor
    func testOnDeviceCRMContainerParsingAndProxyDetection() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("veyo_device_crm_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let crmURL = tempDir.appendingPathComponent("A001C001.CRM")
        try buildSyntheticCRMData().write(to: crmURL)

        let proxyURL = tempDir.appendingPathComponent("A001C001_P.MP4")
        _ = try await SampleClipGenerator.generateCanonLog3TestClip(
            outputURL: proxyURL,
            width: 1280,
            height: 720,
            frameCount: 12,
            fps: 24.0
        )

        let result = try await ClipImportCoordinator.open(url: crmURL)
        guard case .crmContainer(let metadata, let info, let detectedProxy, let isBackendAvailable) = result else {
            XCTFail("Expected .crmContainer result")
            return
        }

        XCTAssertEqual(metadata.pixelWidth, 6000)
        XCTAssertEqual(metadata.pixelHeight, 3164)
        XCTAssertEqual(info.bitDepth, 12)
        XCTAssertEqual(info.nominalFrameRate, 59.94005994, accuracy: 0.02)
        XCTAssertEqual(info.cameraModel, "Canon EOS R6 V")
        XCTAssertEqual(detectedProxy, proxyURL)
        XCTAssertFalse(isBackendAvailable)
    }

    // MARK: - Helpers

    @MainActor
    private func assertValidRec709MP4(url: URL, expectedWidth: Int, expectedHeight: Int) async throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(size, 10_000)

        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertEqual(audioTracks.count, 1)

        let videoTrack = try XCTUnwrap(videoTracks.first)
        let (naturalSize, formatDescs) = try await videoTrack.load(.naturalSize, .formatDescriptions)
        XCTAssertEqual(Int(naturalSize.width.rounded()), expectedWidth)
        XCTAssertEqual(Int(naturalSize.height.rounded()), expectedHeight)

        let desc = try XCTUnwrap(formatDescs.first)
        let primaries = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
        let transfer = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        XCTAssertEqual(primaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
        XCTAssertEqual(transfer, kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
    }

    private func make10Bit422PixelBuffer(lumaNormalized: Double) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            4,
            4,
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let pb else {
            throw NSError(domain: "OnDevicePipelineTests", code: Int(status))
        }
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let code10 = UInt16(min(1023, max(0, Int((lumaNormalized * 1023.0).rounded()))))
        let msbY = code10 << 6
        let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        for row in 0..<4 {
            let ptr = yBase.advanced(by: row * yStride).assumingMemoryBound(to: UInt16.self)
            for col in 0..<4 { ptr[col] = msbY }
        }

        let chromaMSB: UInt16 = 512 << 6
        let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for row in 0..<4 {
            let ptr = uvBase.advanced(by: row * uvStride).assumingMemoryBound(to: UInt16.self)
            for col in 0..<4 { ptr[col] = chromaMSB }
        }
        return pb
    }

    private func readTopLeftRGBA16F(from texture: MTLTexture) -> SIMD3<Float> {
        var pixel: [UInt16] = [0, 0, 0, 0]
        texture.getBytes(&pixel, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        return SIMD3(
            Float(Float16(bitPattern: pixel[0])),
            Float(Float16(bitPattern: pixel[1])),
            Float(Float16(bitPattern: pixel[2]))
        )
    }

    private func buildSyntheticCRMData() -> Data {
        func makeBox(type: String, payload: Data) -> Data {
            var box = Data(count: 8)
            let total = UInt32(8 + payload.count)
            box[0] = UInt8((total >> 24) & 0xFF)
            box[1] = UInt8((total >> 16) & 0xFF)
            box[2] = UInt8((total >> 8) & 0xFF)
            box[3] = UInt8(total & 0xFF)
            box.replaceSubrange(4..<8, with: Data(type.utf8.prefix(4)))
            box.append(payload)
            return box
        }
        func writeU32BE(_ v: UInt32, into d: inout Data, at o: Int) {
            d[o] = UInt8((v >> 24) & 0xFF); d[o + 1] = UInt8((v >> 16) & 0xFF)
            d[o + 2] = UInt8((v >> 8) & 0xFF); d[o + 3] = UInt8(v & 0xFF)
        }
        func writeU16BE(_ v: UInt16, into d: inout Data, at o: Int) {
            d[o] = UInt8((v >> 8) & 0xFF); d[o + 1] = UInt8(v & 0xFF)
        }
        func writeU16LE(_ v: UInt16, into d: inout Data, at o: Int) {
            d[o] = UInt8(v & 0xFF); d[o + 1] = UInt8((v >> 8) & 0xFF)
        }
        func writeU32LE(_ v: UInt32, into d: inout Data, at o: Int) {
            d[o] = UInt8(v & 0xFF); d[o + 1] = UInt8((v >> 8) & 0xFF)
            d[o + 2] = UInt8((v >> 16) & 0xFF); d[o + 3] = UInt8((v >> 24) & 0xFF)
        }

        let ftypPayload = Data("crx ".utf8) + Data([0, 0, 0, 0]) + Data("crx isom".utf8)
        let ftyp = makeBox(type: "ftyp", payload: ftypPayload)

        var mvhd = Data(count: 100)
        writeU32BE(60000, into: &mvhd, at: 12)
        writeU32BE(120120, into: &mvhd, at: 16)

        var uuidPayload = Data([
            0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0,
            0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48,
        ])
        uuidPayload.append(makeBox(type: "CNCV", payload: Data("CanonCRM0001\0".utf8)))

        let makeBytes = Data("Canon\0".utf8)
        let modelBytes = Data("Canon EOS R6 V\0".utf8)
        let makeOff = 34
        let modelOff = makeOff + makeBytes.count
        var tiff = Data(count: modelOff + modelBytes.count)
        tiff[0] = 0x49; tiff[1] = 0x49
        writeU16LE(42, into: &tiff, at: 2)
        writeU32LE(8, into: &tiff, at: 4)
        writeU16LE(2, into: &tiff, at: 8)
        writeU16LE(0x010F, into: &tiff, at: 10); writeU16LE(2, into: &tiff, at: 12)
        writeU32LE(UInt32(makeBytes.count), into: &tiff, at: 14); writeU32LE(UInt32(makeOff), into: &tiff, at: 18)
        writeU16LE(0x0110, into: &tiff, at: 22); writeU16LE(2, into: &tiff, at: 24)
        writeU32LE(UInt32(modelBytes.count), into: &tiff, at: 26); writeU32LE(UInt32(modelOff), into: &tiff, at: 30)
        tiff.replaceSubrange(makeOff..<modelOff, with: makeBytes)
        tiff.replaceSubrange(modelOff..<(modelOff + modelBytes.count), with: modelBytes)
        uuidPayload.append(makeBox(type: "CMT1", payload: tiff))

        var tkhd = Data(count: 84)
        writeU32BE(6000 << 16, into: &tkhd, at: 76)
        writeU32BE(3164 << 16, into: &tkhd, at: 80)
        var mdhd = Data(count: 24)
        writeU32BE(60000, into: &mdhd, at: 12)
        writeU32BE(120120, into: &mdhd, at: 16)
        var hdlr = Data(count: 24)
        hdlr.replaceSubrange(8..<12, with: Data("vide".utf8))
        var entry = Data(count: 86)
        writeU32BE(86, into: &entry, at: 0)
        entry.replaceSubrange(4..<8, with: Data("CRAW".utf8))
        writeU16BE(6000, into: &entry, at: 32)
        writeU16BE(3164, into: &entry, at: 34)
        writeU16BE(12, into: &entry, at: 82)
        var stsdPayload = Data(count: 8)
        writeU32BE(1, into: &stsdPayload, at: 4)
        stsdPayload.append(entry)
        var sttsPayload = Data(count: 16)
        writeU32BE(1, into: &sttsPayload, at: 4)
        writeU32BE(120, into: &sttsPayload, at: 8)
        writeU32BE(1001, into: &sttsPayload, at: 12)

        let stbl = makeBox(type: "stbl", payload: makeBox(type: "stsd", payload: stsdPayload) + makeBox(type: "stts", payload: sttsPayload))
        let mdia = makeBox(type: "mdia", payload: makeBox(type: "mdhd", payload: mdhd) + makeBox(type: "hdlr", payload: hdlr) + makeBox(type: "minf", payload: stbl))
        let trak = makeBox(type: "trak", payload: makeBox(type: "tkhd", payload: tkhd) + mdia)
        let moov = makeBox(type: "moov", payload: makeBox(type: "mvhd", payload: mvhd) + makeBox(type: "uuid", payload: uuidPayload) + trak)
        return ftyp + moov
    }
}
