import Foundation
import VeyoMobileCore

public enum CRMParseError: LocalizedError, Equatable, Sendable {
    case unreadableFile(String)
    case truncatedHeader
    case invalidBoxStructure(String)
    case missingMoovOrVideoTrack

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let msg): "无法打开 .CRM 文件：\(msg)"
        case .truncatedHeader: ".CRM 文件头部不完整或已损坏。"
        case .invalidBoxStructure(let reason): "ISOBMFF 容器结构异常：\(reason)"
        case .missingMoovOrVideoTrack: "未在 .CRM 容器中找到有效的视频轨道或 moov 元数据。"
        }
    }
}

/// Parsed Canon Cinema RAW Light (`.CRM`) ISOBMFF container metadata.
public struct CRMContainerInfo: Equatable, Sendable {
    public let majorBrand: String
    public let compatibleBrands: [String]
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let nominalFrameRate: Double
    public let durationSeconds: Double
    public let frameCount: UInt64
    public let codecFourCC: String
    public let bitDepth: Int
    public let cameraMake: String?
    public let cameraModel: String?
    public let compressorVersion: String?
    public let hasCanonOffsetTable: Bool
    public let hasAudioTrack: Bool
    public let fileSizeBytes: Int64

    public func toClipMetadata(filename: String) -> VideoClipMetadata {
        VideoClipMetadata(
            filename: filename,
            fileSizeBytes: fileSizeBytes,
            containerKind: .canonCRM,
            durationSeconds: durationSeconds,
            nominalFrameRate: nominalFrameRate,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            codecFourCC: codecFourCC,
            codecDisplayName: "Canon Cinema RAW Light",
            bitDepth: bitDepth,
            chromaSubsampling: .rawBayer,
            isFullRange: true,
            colorPrimaries: "Canon Cinema Gamut",
            transferFunction: "Canon RAW / Log",
            ycbcrMatrix: nil,
            cameraMake: cameraMake ?? "Canon",
            cameraModel: cameraModel,
            compressorVersion: compressorVersion,
            hasAudio: hasAudioTrack,
            logProfileHint: .canonRAWLog
        )
    }
}

/// Streaming pure-Swift ISOBMFF / QuickTime Atom parser for Canon `.CRM` files.
/// Never loads `mdat` payloads into RAM, making it safe for multi-gigabyte CFexpress/SD clips.
public enum CRMContainerParser {
    private static let canonUUID: [UInt8] = [
        0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0,
        0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48,
    ]
    private static let maxMetadataBoxReadBytes: UInt64 = 16 * 1024 * 1024

    private struct BoxHeader {
        let type: String
        let startOffset: UInt64
        let headerSize: UInt64
        let totalSize: UInt64
        var payloadOffset: UInt64 { startOffset + headerSize }
        var payloadSize: UInt64 { totalSize - headerSize }
        var endOffset: UInt64 { startOffset + totalSize }
    }

    private struct TrackParseAccumulator {
        var handlerType: String = ""
        var tkhdWidth: Int = 0
        var tkhdHeight: Int = 0
        var mediaTimescale: UInt32 = 0
        var mediaDuration: UInt64 = 0
        var sampleFourCC: String = ""
        var stsdWidth: Int = 0
        var stsdHeight: Int = 0
        var stsdBitDepth: Int?
        var sampleCount: UInt64 = 0
        var firstSampleDelta: UInt32 = 0
    }

    private struct ParseState {
        var majorBrand: String = ""
        var compatibleBrands: [String] = []
        var mvhdTimescale: UInt32 = 0
        var mvhdDuration: UInt64 = 0
        var cameraMake: String?
        var cameraModel: String?
        var compressorVersion: String?
        var hasCanonOffsetTable: Bool = false
        var videoTrack: TrackParseAccumulator?
        var hasAudioTrack: Bool = false
    }

    public static func parse(url: URL) throws -> CRMContainerInfo {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw CRMParseError.unreadableFile(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 12 else {
            throw CRMParseError.truncatedHeader
        }

        var state = ParseState()
        var offset: UInt64 = 0
        var foundFtyp = false
        var foundMoov = false

        while offset + 8 <= fileSize {
            let box = try readBoxHeader(handle: handle, at: offset, limit: fileSize)
            if box.type == "ftyp" {
                foundFtyp = true
                let data = try readPayload(handle: handle, box: box, maxBytes: 4096)
                parseFtyp(data, into: &state)
            } else if box.type == "moov" {
                foundMoov = true
                try parseContainer(
                    handle: handle,
                    start: box.payloadOffset,
                    end: box.endOffset,
                    into: &state
                )
            }
            // Intentionally skip `mdat` and unknown huge boxes without reading their payload.
            if box.endOffset <= offset { break }
            offset = box.endOffset
        }

        guard foundFtyp else {
            throw CRMParseError.truncatedHeader
        }
        guard foundMoov, let vTrack = state.videoTrack else {
            throw CRMParseError.missingMoovOrVideoTrack
        }

        let width = vTrack.stsdWidth > 0 ? vTrack.stsdWidth : vTrack.tkhdWidth
        let height = vTrack.stsdHeight > 0 ? vTrack.stsdHeight : vTrack.tkhdHeight
        guard width > 0 && height > 0 else {
            throw CRMParseError.missingMoovOrVideoTrack
        }

        let durationSeconds: Double
        if vTrack.mediaTimescale > 0 && vTrack.mediaDuration > 0 {
            durationSeconds = Double(vTrack.mediaDuration) / Double(vTrack.mediaTimescale)
        } else if state.mvhdTimescale > 0 && state.mvhdDuration > 0 {
            durationSeconds = Double(state.mvhdDuration) / Double(state.mvhdTimescale)
        } else {
            durationSeconds = 0
        }

        let nominalFPS: Double
        if vTrack.mediaTimescale > 0 && vTrack.firstSampleDelta > 0 {
            nominalFPS = Double(vTrack.mediaTimescale) / Double(vTrack.firstSampleDelta)
        } else if durationSeconds > 0 && vTrack.sampleCount > 0 {
            nominalFPS = Double(vTrack.sampleCount) / durationSeconds
        } else {
            nominalFPS = 0
        }

        let fourCC = vTrack.sampleFourCC.isEmpty ? "CRAW" : vTrack.sampleFourCC
        let bitDepth = vTrack.stsdBitDepth ?? 12

        return CRMContainerInfo(
            majorBrand: state.majorBrand,
            compatibleBrands: state.compatibleBrands,
            pixelWidth: width,
            pixelHeight: height,
            nominalFrameRate: nominalFPS,
            durationSeconds: durationSeconds,
            frameCount: vTrack.sampleCount,
            codecFourCC: fourCC,
            bitDepth: bitDepth,
            cameraMake: state.cameraMake,
            cameraModel: state.cameraModel,
            compressorVersion: state.compressorVersion,
            hasCanonOffsetTable: state.hasCanonOffsetTable,
            hasAudioTrack: state.hasAudioTrack,
            fileSizeBytes: Int64(clamping: fileSize)
        )
    }

    // MARK: - Box Navigation

    private static func readBoxHeader(handle: FileHandle, at offset: UInt64, limit: UInt64) throws -> BoxHeader {
        try handle.seek(toOffset: offset)
        guard let headData = try handle.read(upToCount: 8), headData.count == 8 else {
            throw CRMParseError.truncatedHeader
        }
        let size32 = UInt64(readUInt32BE(headData, at: 0))
        let type = readFourCC(headData, at: 4)

        var headerSize: UInt64 = 8
        var totalSize: UInt64 = size32
        if size32 == 1 {
            guard offset + 16 <= limit,
                  let extData = try handle.read(upToCount: 8),
                  extData.count == 8 else {
                throw CRMParseError.truncatedHeader
            }
            headerSize = 16
            totalSize = readUInt64BE(extData, at: 0)
        } else if size32 == 0 {
            totalSize = limit - offset
        }

        guard totalSize >= headerSize, offset + totalSize <= limit else {
            throw CRMParseError.invalidBoxStructure("Box '\(type)' at offset \(offset) exceeds file bounds.")
        }
        return BoxHeader(type: type, startOffset: offset, headerSize: headerSize, totalSize: totalSize)
    }

    private static func readPayload(handle: FileHandle, box: BoxHeader, maxBytes: UInt64 = maxMetadataBoxReadBytes) throws -> Data {
        let count = Int(min(box.payloadSize, maxBytes))
        guard count > 0 else { return Data() }
        try handle.seek(toOffset: box.payloadOffset)
        return (try handle.read(upToCount: count)) ?? Data()
    }

    private static func parseContainer(
        handle: FileHandle,
        start: UInt64,
        end: UInt64,
        into state: inout ParseState
    ) throws {
        var cursor = start
        while cursor + 8 <= end {
            let box = try readBoxHeader(handle: handle, at: cursor, limit: end)
            switch box.type {
            case "mvhd":
                let data = try readPayload(handle: handle, box: box, maxBytes: 256)
                parseMvhd(data, into: &state)
            case "uuid":
                let data = try readPayload(handle: handle, box: box)
                parseCanonUUID(data, into: &state)
            case "trak":
                var track = TrackParseAccumulator()
                try parseTrackContainer(handle: handle, start: box.payloadOffset, end: box.endOffset, into: &track)
                if track.handlerType == "vide" || track.sampleFourCC == "CRAW" {
                    if state.videoTrack == nil {
                        state.videoTrack = track
                    }
                } else if track.handlerType == "soun" {
                    state.hasAudioTrack = true
                }
            case "udta", "meta":
                if box.payloadSize > 4 {
                    let subStart = box.type == "meta" ? box.payloadOffset + 4 : box.payloadOffset
                    if subStart + 8 <= box.endOffset {
                        try? parseContainer(handle: handle, start: subStart, end: box.endOffset, into: &state)
                    }
                }
            default:
                break
            }
            if box.endOffset <= cursor { break }
            cursor = box.endOffset
        }
    }

    private static func parseTrackContainer(
        handle: FileHandle,
        start: UInt64,
        end: UInt64,
        into track: inout TrackParseAccumulator
    ) throws {
        var cursor = start
        while cursor + 8 <= end {
            let box = try readBoxHeader(handle: handle, at: cursor, limit: end)
            switch box.type {
            case "mdia", "minf", "stbl":
                try parseTrackContainer(handle: handle, start: box.payloadOffset, end: box.endOffset, into: &track)
            case "tkhd":
                let data = try readPayload(handle: handle, box: box, maxBytes: 256)
                parseTkhd(data, into: &track)
            case "mdhd":
                let data = try readPayload(handle: handle, box: box, maxBytes: 128)
                parseMdhd(data, into: &track)
            case "hdlr":
                let data = try readPayload(handle: handle, box: box, maxBytes: 128)
                if data.count >= 12 {
                    track.handlerType = readFourCC(data, at: 8)
                }
            case "stsd":
                let data = try readPayload(handle: handle, box: box, maxBytes: 4096)
                parseStsd(data, into: &track)
            case "stts":
                let data = try readPayload(handle: handle, box: box, maxBytes: 65536)
                parseStts(data, into: &track)
            default:
                break
            }
            if box.endOffset <= cursor { break }
            cursor = box.endOffset
        }
    }

    // MARK: - Atom Payload Decoders

    private static func parseFtyp(_ data: Data, into state: inout ParseState) {
        guard data.count >= 8 else { return }
        state.majorBrand = readFourCC(data, at: 0)
        var cursor = 8
        while cursor + 4 <= data.count {
            state.compatibleBrands.append(readFourCC(data, at: cursor))
            cursor += 4
        }
    }

    private static func parseMvhd(_ data: Data, into state: inout ParseState) {
        guard data.count >= 20 else { return }
        let version = data[data.startIndex]
        if version == 1 && data.count >= 32 {
            state.mvhdTimescale = readUInt32BE(data, at: 20)
            state.mvhdDuration = readUInt64BE(data, at: 24)
        } else if version == 0 && data.count >= 20 {
            state.mvhdTimescale = readUInt32BE(data, at: 12)
            state.mvhdDuration = UInt64(readUInt32BE(data, at: 16))
        }
    }

    private static func parseTkhd(_ data: Data, into track: inout TrackParseAccumulator) {
        guard data.count >= 84 else { return }
        let version = data[data.startIndex]
        let widthOffset = (version == 1) ? 88 : 76
        let heightOffset = widthOffset + 4
        guard data.count >= heightOffset + 4 else { return }
        track.tkhdWidth = Int(readUInt32BE(data, at: widthOffset) >> 16)
        track.tkhdHeight = Int(readUInt32BE(data, at: heightOffset) >> 16)
    }

    private static func parseMdhd(_ data: Data, into track: inout TrackParseAccumulator) {
        guard data.count >= 20 else { return }
        let version = data[data.startIndex]
        if version == 1 && data.count >= 32 {
            track.mediaTimescale = readUInt32BE(data, at: 20)
            track.mediaDuration = readUInt64BE(data, at: 24)
        } else if version == 0 && data.count >= 20 {
            track.mediaTimescale = readUInt32BE(data, at: 12)
            track.mediaDuration = UInt64(readUInt32BE(data, at: 16))
        }
    }

    private static func parseStsd(_ data: Data, into track: inout TrackParseAccumulator) {
        // FullBox (4) + entry_count (4) + sample entry header (8+)
        guard data.count >= 16 else { return }
        let entryCount = readUInt32BE(data, at: 4)
        guard entryCount >= 1 else { return }
        let entrySize = Int(readUInt32BE(data, at: 8))
        guard entrySize >= 8 else { return }
        let fourCC = readFourCC(data, at: 12)
        track.sampleFourCC = fourCC

        // VisualSampleEntry layout starting at offset 8:
        // +0..7: size + type, +8..15: reserved/data_ref, +32..35: width(u16)/height(u16), +82..83: depth(u16)
        let entryStart = 8
        if data.count >= entryStart + 36 {
            let w = Int(readUInt16BE(data, at: entryStart + 32))
            let h = Int(readUInt16BE(data, at: entryStart + 34))
            if w > 0 && h > 0 {
                track.stsdWidth = w
                track.stsdHeight = h
            }
        }
        if data.count >= entryStart + 84 {
            let depth = Int(readUInt16BE(data, at: entryStart + 82))
            if (8...16).contains(depth) {
                track.stsdBitDepth = depth
            }
        }
        // Check embedded Canon CRAW sub-boxes after VisualSampleEntry (86 bytes) if present.
        if fourCC == "CRAW" && data.count > entryStart + 86 {
            var cursor = entryStart + 86
            let limit = min(data.count, entryStart + entrySize)
            while cursor + 8 <= limit {
                let subSize = Int(readUInt32BE(data, at: cursor))
                let subType = readFourCC(data, at: cursor + 4)
                guard subSize >= 8, cursor + subSize <= limit else { break }
                if subType == "CMP1" && subSize >= 16 {
                    // Canon CMP1 stores bit depth at payload byte 5 or 10 depending on revision when 10..14.
                    let candidate = Int(data[data.startIndex + cursor + 12])
                    if (10...16).contains(candidate) {
                        track.stsdBitDepth = candidate
                    }
                }
                cursor += subSize
            }
        }
    }

    private static func parseStts(_ data: Data, into track: inout TrackParseAccumulator) {
        guard data.count >= 8 else { return }
        let entryCount = Int(readUInt32BE(data, at: 4))
        var cursor = 8
        var totalSamples: UInt64 = 0
        for index in 0..<entryCount {
            guard cursor + 8 <= data.count else { break }
            let count = readUInt32BE(data, at: cursor)
            let delta = readUInt32BE(data, at: cursor + 4)
            totalSamples += UInt64(count)
            if index == 0 {
                track.firstSampleDelta = delta
            }
            cursor += 8
        }
        track.sampleCount = totalSamples
    }

    private static func parseCanonUUID(_ data: Data, into state: inout ParseState) {
        guard data.count >= 16 else { return }
        let uuidBytes = Array(data.prefix(16))
        guard uuidBytes == canonUUID else { return }

        var cursor = 16
        while cursor + 8 <= data.count {
            let subSize = Int(readUInt32BE(data, at: cursor))
            let subType = readFourCC(data, at: cursor + 4)
            guard subSize >= 8, cursor + subSize <= data.count else { break }
            let payload = data.subdata(in: (data.startIndex + cursor + 8)..<(data.startIndex + cursor + subSize))

            switch subType {
            case "CNCV":
                state.compressorVersion = extractASCIIString(payload)
            case "CTBO":
                state.hasCanonOffsetTable = true
            case "CMT1":
                let tiff = parseTIFFMakeModel(payload)
                if let make = tiff.make { state.cameraMake = make }
                if let model = tiff.model { state.cameraModel = model }
            default:
                break
            }
            cursor += subSize
        }
    }

    private static func parseTIFFMakeModel(_ data: Data) -> (make: String?, model: String?) {
        guard data.count >= 8 else { return (nil, nil) }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let littleEndian: Bool
        if b0 == 0x49 && b1 == 0x49 {
            littleEndian = true
        } else if b0 == 0x4D && b1 == 0x4D {
            littleEndian = false
        } else {
            return (nil, nil)
        }

        let magic = readUInt16(data, at: 2, littleEndian: littleEndian)
        guard magic == 42 else { return (nil, nil) }
        let ifdOffset = Int(readUInt32(data, at: 4, littleEndian: littleEndian))
        guard ifdOffset >= 8, ifdOffset + 2 <= data.count else { return (nil, nil) }

        let entryCount = Int(readUInt16(data, at: ifdOffset, littleEndian: littleEndian))
        var make: String?
        var model: String?
        var cursor = ifdOffset + 2

        for _ in 0..<entryCount {
            guard cursor + 12 <= data.count else { break }
            let tag = readUInt16(data, at: cursor, littleEndian: littleEndian)
            let fieldType = readUInt16(data, at: cursor + 2, littleEndian: littleEndian)
            let count = Int(readUInt32(data, at: cursor + 4, littleEndian: littleEndian))

            if fieldType == 2 && count > 0 && (tag == 0x010F || tag == 0x0110) {
                let rawBytes: Data?
                if count <= 4 {
                    rawBytes = data.subdata(in: (data.startIndex + cursor + 8)..<(data.startIndex + cursor + 8 + count))
                } else {
                    let valueOffset = Int(readUInt32(data, at: cursor + 8, littleEndian: littleEndian))
                    if valueOffset >= 0 && valueOffset + count <= data.count {
                        rawBytes = data.subdata(in: (data.startIndex + valueOffset)..<(data.startIndex + valueOffset + count))
                    } else {
                        rawBytes = nil
                    }
                }
                if let rawBytes, let str = extractASCIIString(rawBytes) {
                    if tag == 0x010F { make = str }
                    if tag == 0x0110 { model = str }
                }
            }
            cursor += 12
        }
        return (make, model)
    }

    // MARK: - Binary Helpers

    private static func extractASCIIString(_ data: Data) -> String? {
        let filtered = data.prefix { $0 != 0 }
        guard !filtered.isEmpty,
              let text = String(bytes: filtered, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func readFourCC(_ data: Data, at offset: Int) -> String {
        let s = data.startIndex + offset
        let bytes = [data[s], data[s + 1], data[s + 2], data[s + 3]]
        return String(bytes.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "?" })
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let s = data.startIndex + offset
        return (UInt16(data[s]) << 8) | UInt16(data[s + 1])
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let s = data.startIndex + offset
        return (UInt32(data[s]) << 24) |
               (UInt32(data[s + 1]) << 16) |
               (UInt32(data[s + 2]) << 8) |
               UInt32(data[s + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let high = UInt64(readUInt32BE(data, at: offset))
        let low = UInt64(readUInt32BE(data, at: offset + 4))
        return (high << 32) | low
    }

    private static func readUInt16(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt16 {
        let s = data.startIndex + offset
        if littleEndian {
            return UInt16(data[s]) | (UInt16(data[s + 1]) << 8)
        }
        return (UInt16(data[s]) << 8) | UInt16(data[s + 1])
    }

    private static func readUInt32(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt32 {
        let s = data.startIndex + offset
        if littleEndian {
            return UInt32(data[s]) |
                   (UInt32(data[s + 1]) << 8) |
                   (UInt32(data[s + 2]) << 16) |
                   (UInt32(data[s + 3]) << 24)
        }
        return readUInt32BE(data, at: offset)
    }
}
