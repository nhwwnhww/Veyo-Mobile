import Foundation
import XCTest
@testable import VeyoVideoEngine

final class CRMContainerParserTests: XCTestCase {
    func testParseSyntheticCanonCRMContainer() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("crm_parser_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let crmURL = tempDir.appendingPathComponent("A001C001.CRM")
        let data = buildSyntheticCRMData()
        try data.write(to: crmURL)

        let info = try CRMContainerParser.parse(url: crmURL)
        XCTAssertEqual(info.majorBrand, "crx ")
        XCTAssertEqual(info.pixelWidth, 6000)
        XCTAssertEqual(info.pixelHeight, 3164)
        XCTAssertEqual(info.bitDepth, 12)
        XCTAssertEqual(info.codecFourCC, "CRAW")
        XCTAssertEqual(info.frameCount, 120)
        XCTAssertEqual(info.nominalFrameRate, 59.94005994, accuracy: 0.01)
        XCTAssertEqual(info.durationSeconds, 2.002, accuracy: 0.005)
        XCTAssertEqual(info.cameraMake, "Canon")
        XCTAssertEqual(info.cameraModel, "Canon EOS R6 V")
        XCTAssertEqual(info.compressorVersion, "CanonCRM0001")
        XCTAssertTrue(info.hasCanonOffsetTable)
        XCTAssertTrue(info.hasAudioTrack)

        let clipMeta = info.toClipMetadata(filename: crmURL.lastPathComponent)
        XCTAssertEqual(clipMeta.compactBadgeText, "6K 12-bit .CRM")
    }

    func testTruncatedFileThrowsCRMParseError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("broken_\(UUID().uuidString).CRM")
        try Data([0x00, 0x00, 0x00, 0x04]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try CRMContainerParser.parse(url: url)) { error in
            XCTAssertEqual(error as? CRMParseError, .truncatedHeader)
        }
    }

    func testCompanionProxyResolverAndHonestBackendStatus() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("crm_proxy_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let crmURL = tempDir.appendingPathComponent("B003C002.CRM")
        try Data().write(to: crmURL)
        XCTAssertNil(CRMProxyResolver.findCompanionProxy(for: crmURL))

        let proxyURL = tempDir.appendingPathComponent("B003C002_P.MP4")
        try Data([0x00]).write(to: proxyURL)
        XCTAssertEqual(CRMProxyResolver.findCompanionProxy(for: crmURL), proxyURL)

        let backend = CCRMBridgeBackend()
        XCTAssertFalse(backend.isAvailable)
    }

    // MARK: - Synthetic ISOBMFF Builder

    private func buildSyntheticCRMData() -> Data {
        var ftypPayload = Data("crx ".utf8)
        ftypPayload.append(contentsOf: [0, 0, 0, 0])
        ftypPayload.append(Data("crx isom".utf8))
        let ftyp = makeBox(type: "ftyp", payload: ftypPayload)

        // mvhd v0
        var mvhdPayload = Data(count: 100)
        writeUInt32BE(60000, into: &mvhdPayload, at: 12)
        writeUInt32BE(120120, into: &mvhdPayload, at: 16)
        let mvhd = makeBox(type: "mvhd", payload: mvhdPayload)

        // Canon UUID box
        var uuidPayload = Data([
            0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0,
            0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48,
        ])
        uuidPayload.append(makeBox(type: "CNCV", payload: Data("CanonCRM0001\0".utf8)))
        uuidPayload.append(makeBox(type: "CTBO", payload: Data(count: 16)))
        uuidPayload.append(makeBox(type: "CMT1", payload: makeTIFFMakeModel(make: "Canon\0", model: "Canon EOS R6 V\0")))
        let canonUUID = makeBox(type: "uuid", payload: uuidPayload)

        // Video track
        var tkhdPayload = Data(count: 84)
        writeUInt32BE(6000 << 16, into: &tkhdPayload, at: 76)
        writeUInt32BE(3164 << 16, into: &tkhdPayload, at: 80)
        let tkhd = makeBox(type: "tkhd", payload: tkhdPayload)

        var mdhdPayload = Data(count: 24)
        writeUInt32BE(60000, into: &mdhdPayload, at: 12)
        writeUInt32BE(120120, into: &mdhdPayload, at: 16)
        let mdhd = makeBox(type: "mdhd", payload: mdhdPayload)

        var hdlrPayload = Data(count: 24)
        hdlrPayload.replaceSubrange(8..<12, with: Data("vide".utf8))
        let hdlr = makeBox(type: "hdlr", payload: hdlrPayload)

        // stsd with CRAW VisualSampleEntry (86 bytes)
        var entry = Data(count: 86)
        writeUInt32BE(86, into: &entry, at: 0)
        entry.replaceSubrange(4..<8, with: Data("CRAW".utf8))
        writeUInt16BE(6000, into: &entry, at: 32)
        writeUInt16BE(3164, into: &entry, at: 34)
        writeUInt16BE(12, into: &entry, at: 82)
        var stsdPayload = Data(count: 8)
        writeUInt32BE(1, into: &stsdPayload, at: 4)
        stsdPayload.append(entry)
        let stsd = makeBox(type: "stsd", payload: stsdPayload)

        var sttsPayload = Data(count: 16)
        writeUInt32BE(1, into: &sttsPayload, at: 4)
        writeUInt32BE(120, into: &sttsPayload, at: 8)
        writeUInt32BE(1001, into: &sttsPayload, at: 12)
        let stts = makeBox(type: "stts", payload: sttsPayload)

        let stbl = makeBox(type: "stbl", payload: stsd + stts)
        let minf = makeBox(type: "minf", payload: stbl)
        let mdia = makeBox(type: "mdia", payload: mdhd + hdlr + minf)
        let videoTrak = makeBox(type: "trak", payload: tkhd + mdia)

        // Audio track
        var sounHdlrPayload = Data(count: 24)
        sounHdlrPayload.replaceSubrange(8..<12, with: Data("soun".utf8))
        let audioTrak = makeBox(
            type: "trak",
            payload: makeBox(type: "mdia", payload: makeBox(type: "hdlr", payload: sounHdlrPayload))
        )

        let moov = makeBox(type: "moov", payload: mvhd + canonUUID + videoTrak + audioTrak)

        // 64-bit extended mdat box (header size 16, payload 0)
        var mdat = Data(count: 16)
        writeUInt32BE(1, into: &mdat, at: 0)
        mdat.replaceSubrange(4..<8, with: Data("mdat".utf8))
        writeUInt64BE(16, into: &mdat, at: 8)

        return ftyp + moov + mdat
    }

    private func makeTIFFMakeModel(make: String, model: String) -> Data {
        let makeBytes = Data(make.utf8)
        let modelBytes = Data(model.utf8)
        let makeOffset = 8 + 2 + 24
        let modelOffset = makeOffset + makeBytes.count

        var tiff = Data(count: modelOffset + modelBytes.count)
        tiff[0] = 0x49
        tiff[1] = 0x49 // II little-endian
        writeUInt16LE(42, into: &tiff, at: 2)
        writeUInt32LE(8, into: &tiff, at: 4)
        writeUInt16LE(2, into: &tiff, at: 8)

        // Entry 0: Make (0x010F), ASCII (2)
        writeUInt16LE(0x010F, into: &tiff, at: 10)
        writeUInt16LE(2, into: &tiff, at: 12)
        writeUInt32LE(UInt32(makeBytes.count), into: &tiff, at: 14)
        writeUInt32LE(UInt32(makeOffset), into: &tiff, at: 18)

        // Entry 1: Model (0x0110), ASCII (2)
        writeUInt16LE(0x0110, into: &tiff, at: 22)
        writeUInt16LE(2, into: &tiff, at: 24)
        writeUInt32LE(UInt32(modelBytes.count), into: &tiff, at: 26)
        writeUInt32LE(UInt32(modelOffset), into: &tiff, at: 30)

        tiff.replaceSubrange(makeOffset..<(makeOffset + makeBytes.count), with: makeBytes)
        tiff.replaceSubrange(modelOffset..<(modelOffset + modelBytes.count), with: modelBytes)
        return tiff
    }

    private func makeBox(type: String, payload: Data) -> Data {
        var box = Data(count: 8)
        writeUInt32BE(UInt32(8 + payload.count), into: &box, at: 0)
        box.replaceSubrange(4..<8, with: Data(type.utf8.prefix(4)))
        box.append(payload)
        return box
    }

    private func writeUInt16BE(_ v: UInt16, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((v >> 8) & 0xFF)
        data[offset + 1] = UInt8(v & 0xFF)
    }

    private func writeUInt32BE(_ v: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((v >> 24) & 0xFF)
        data[offset + 1] = UInt8((v >> 16) & 0xFF)
        data[offset + 2] = UInt8((v >> 8) & 0xFF)
        data[offset + 3] = UInt8(v & 0xFF)
    }

    private func writeUInt64BE(_ v: UInt64, into data: inout Data, at offset: Int) {
        writeUInt32BE(UInt32((v >> 32) & 0xFFFF_FFFF), into: &data, at: offset)
        writeUInt32BE(UInt32(v & 0xFFFF_FFFF), into: &data, at: offset + 4)
    }

    private func writeUInt16LE(_ v: UInt16, into data: inout Data, at offset: Int) {
        data[offset] = UInt8(v & 0xFF)
        data[offset + 1] = UInt8((v >> 8) & 0xFF)
    }

    private func writeUInt32LE(_ v: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8(v & 0xFF)
        data[offset + 1] = UInt8((v >> 8) & 0xFF)
        data[offset + 2] = UInt8((v >> 16) & 0xFF)
        data[offset + 3] = UInt8((v >> 24) & 0xFF)
    }
}
