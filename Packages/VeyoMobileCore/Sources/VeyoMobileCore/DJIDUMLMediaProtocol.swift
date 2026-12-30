import Foundation

/// DJI DUML (`0x55`) framing CRC-8 and CRC-16 helpers (used by Osmo Action Wi-Fi media & telemetry links).
public enum DJIDUMLCRC {
    public static func crc8(_ data: Data) -> UInt8 {
        var crc: UInt8 = 0x77
        for byte in data {
            crc ^= byte
            for _ in 0..<8 {
                if (crc & 0x01) != 0 {
                    crc = (crc >> 1) ^ 0x8C
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    public static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0x3692
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0x8408
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}

/// Decoded DJI DUML (`0x55`) packet for Wi-Fi media list (`0x00/0x26`, `0x00/0x27`) & camera control.
public struct DJIDUMLFrame: Equatable, Sendable {
    public static let sof: UInt8 = 0x55
    public static let minimumLength = 13 // 4B header + 2B sender/receiver + 2B seq + 3B cmdType/cmdSet/cmdID + 2B CRC16

    public let sender: UInt8
    public let receiver: UInt8
    public let sequence: UInt16
    public let cmdType: UInt8
    public let cmdSet: UInt8
    public let cmdID: UInt8
    public let payload: Data

    public init(
        sender: UInt8 = 0x02,
        receiver: UInt8 = 0x01,
        sequence: UInt16,
        cmdType: UInt8 = 0x40,
        cmdSet: UInt8,
        cmdID: UInt8,
        payload: Data = Data()
    ) {
        self.sender = sender
        self.receiver = receiver
        self.sequence = sequence
        self.cmdType = cmdType
        self.cmdSet = cmdSet
        self.cmdID = cmdID
        self.payload = payload
    }
}

/// Pure Swift DJI DUML (`0x55`) encoder/decoder for Osmo Action Wi-Fi media operations.
public enum DJIDUMLCodec {
    public static func encode(_ frame: DJIDUMLFrame) -> Data {
        let totalLen = DJIDUMLFrame.minimumLength + frame.payload.count
        let verLen: UInt16 = (UInt16(1) << 10) | UInt16(totalLen & 0x03FF)

        var header = Data(capacity: 4)
        header.append(DJIDUMLFrame.sof)
        header.append(UInt8(verLen & 0xFF))
        header.append(UInt8((verLen >> 8) & 0xFF))
        header.append(DJIDUMLCRC.crc8(header))

        var body = Data(capacity: totalLen)
        body.append(header)
        body.append(frame.sender)
        body.append(frame.receiver)
        body.append(UInt8(frame.sequence & 0xFF))
        body.append(UInt8((frame.sequence >> 8) & 0xFF))
        body.append(frame.cmdType)
        body.append(frame.cmdSet)
        body.append(frame.cmdID)
        body.append(frame.payload)

        let packetCRC = DJIDUMLCRC.crc16(body)
        body.append(UInt8(packetCRC & 0xFF))
        body.append(UInt8((packetCRC >> 8) & 0xFF))
        return body
    }

    public static func decode(_ data: Data) -> DJIDUMLFrame? {
        guard data.count >= DJIDUMLFrame.minimumLength,
              data[data.startIndex] == DJIDUMLFrame.sof else {
            return nil
        }
        let b = data.startIndex
        let verLen = UInt16(data[b + 1]) | (UInt16(data[b + 2]) << 8)
        let length = Int(verLen & 0x03FF)
        guard length >= DJIDUMLFrame.minimumLength, length <= data.count else {
            return nil
        }
        guard DJIDUMLCRC.crc8(Data(data[b..<(b + 3)])) == data[b + 3] else {
            return nil
        }
        let crcIdx = b + length - 2
        let expectedCRC16 = UInt16(data[crcIdx]) | (UInt16(data[crcIdx + 1]) << 8)
        guard DJIDUMLCRC.crc16(Data(data[b..<crcIdx])) == expectedCRC16 else {
            return nil
        }

        return DJIDUMLFrame(
            sender: data[b + 4],
            receiver: data[b + 5],
            sequence: UInt16(data[b + 6]) | (UInt16(data[b + 7]) << 8),
            cmdType: data[b + 8],
            cmdSet: data[b + 9],
            cmdID: data[b + 10],
            payload: Data(data[(b + 11)..<crcIdx])
        )
    }

    /// Builds a DUML media list page query (`0x00/0x26`) for Osmo Action 5 Pro / Pocket 3.
    public static func buildMediaListRequest(startIndex: UInt32 = 1, count: UInt16 = 30, seq: UInt16) -> Data {
        var payload = Data(capacity: 14)
        payload.append(0x01) // media list subtype
        payload.append(0x00)
        payload.append(UInt8(startIndex & 0xFF))
        payload.append(UInt8((startIndex >> 8) & 0xFF))
        payload.append(UInt8((startIndex >> 16) & 0xFF))
        payload.append(UInt8((startIndex >> 24) & 0xFF))
        payload.append(UInt8(count & 0xFF))
        payload.append(UInt8((count >> 8) & 0xFF))
        return encode(DJIDUMLFrame(sequence: seq, cmdSet: 0x00, cmdID: 0x26, payload: payload))
    }

    /// Length-prefixed UTF-8 string helper used by DJI DUML Wi-Fi / pairing payloads.
    public static func packString(_ value: String) -> Data {
        let utf8 = Data(value.utf8)
        var out = Data(capacity: 1 + utf8.count)
        out.append(UInt8(min(utf8.count, 255)))
        out.append(utf8.prefix(255))
        return out
    }

    /// Builds DUML `SetPairingPIN` (`0x07/0x45`) used for BLE Wi-Fi wake & TCP `:7001` poke.
    public static func buildSetPairingPIN(identifier: String = "veyo", pin: String = "osmo", seq: UInt16) -> Data {
        var payload = Data()
        payload.append(packString(identifier))
        payload.append(packString(pin))
        return encode(DJIDUMLFrame(sender: 0x02, receiver: 0x07, sequence: seq, cmdType: 0x40, cmdSet: 0x07, cmdID: 0x45, payload: payload))
    }

    /// Builds DUML `ConnectToWiFi` (`0x07/0x47`) over BLE GATT `FFF5` to activate the Action 5 Pro 5.8 GHz SoftAP.
    public static func buildConnectToWiFi(ssid: String, password: String, seq: UInt16) -> Data {
        var payload = Data()
        payload.append(packString(ssid))
        payload.append(packString(password))
        return encode(DJIDUMLFrame(sender: 0x02, receiver: 0x07, sequence: seq, cmdType: 0x40, cmdSet: 0x07, cmdID: 0x47, payload: payload))
    }

    /// Builds DUML app registration (`0x00/0x88`) for UDP `9004` datalink keepalive.
    public static func buildAppRegister(seq: UInt16) -> Data {
        let payload = Data([0x1A, 0x00, 0x00, 0x00, 0x00])
        return encode(DJIDUMLFrame(sender: 0x02, receiver: 0x01, sequence: seq, cmdType: 0x40, cmdSet: 0x00, cmdID: 0x88, payload: payload))
    }

    /// Builds DUML device-info registration (`0x00/0x81`) for UDP `9004` datalink.
    public static func buildDeviceInfoRegister(seq: UInt16) -> Data {
        let payload = Data("VeyoMobile".utf8)
        return encode(DJIDUMLFrame(sender: 0x02, receiver: 0x01, sequence: seq, cmdType: 0x40, cmdSet: 0x00, cmdID: 0x81, payload: payload))
    }

    /// Scans an arbitrary TCP/UDP datagram buffer for CRC-valid `0x55` DUML frames (sidestepping transport wrapping headers).
    public static func scanFrames(in data: Data) -> [DJIDUMLFrame] {
        guard data.count >= DJIDUMLFrame.minimumLength else { return [] }
        var frames: [DJIDUMLFrame] = []
        let bytes = [UInt8](data)
        var i = 0
        while i + DJIDUMLFrame.minimumLength <= bytes.count {
            if bytes[i] == DJIDUMLFrame.sof {
                let slice = Data(bytes[i..<bytes.count])
                if let frame = decode(slice) {
                    frames.append(frame)
                    i += DJIDUMLFrame.minimumLength + frame.payload.count
                    continue
                }
            }
            i += 1
        }
        return frames
    }

    /// Parses DJI filename timestamps like `DJI_20260511142530_0012_D.MP4` or `CAM_20260511142530_0012_D.JPG`.
    public static func parseCaptureDate(fromFilename filename: String) -> Date? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:DJI|CAM|ORG)_(\d{14})"#),
              let match = regex.firstMatch(in: filename, range: NSRange(filename.startIndex..<filename.endIndex, in: filename)),
              let range = Range(match.range(at: 1), in: filename) else {
            return nil
        }
        let stamp = String(filename[range])
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss"
        return f.date(from: stamp)
    }

    /// Extracts DJI media paths (`DCIM/.../*.MP4|MOV|JPG|JPEG|DNG`) from reassembled `0x00/0x27` DUML payloads
    /// and builds Action 5 Pro `/v2?storage={0|1}&path=...` download and thumbnail URLs.
    public static func extractMediaItems(fromPayload data: Data, host: String, storage: Int) -> [DJIRemoteMediaItem] {
        guard let ascii = String(bytes: data.map { ($0 >= 0x20 && $0 <= 0x7E) ? $0 : 0x20 }, encoding: .ascii),
              let regex = try? NSRegularExpression(
                pattern: #"(?:DCIM/[A-Za-z0-9_]+/)?[A-Za-z0-9_]+\.(?:MP4|MOV|JPG|JPEG|DNG)"#,
                options: [.caseInsensitive]
              ) else {
            return []
        }
        let range = NSRange(ascii.startIndex..<ascii.endIndex, in: ascii)
        let matches = regex.matches(in: ascii, range: range)
        var seen: Set<String> = []
        var items: [DJIRemoteMediaItem] = []

        for match in matches {
            guard let r = Range(match.range, in: ascii) else { continue }
            let rawPath = String(ascii[r])
            let normalizedPath = rawPath.hasPrefix("DCIM/") ? rawPath : "DCIM/DJI_001/\(rawPath)"
            guard seen.insert(normalizedPath).inserted else { continue }

            let filename = URL(fileURLWithPath: normalizedPath).lastPathComponent
            let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
            let mediaType: DJIRemoteMediaType = (ext == "dng") ? .dngRaw : ((ext == "jpg" || ext == "jpeg") ? .photo : .video)
            let encodedPath = normalizedPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? normalizedPath
            let downloadURL = "http://\(host)/v2?storage=\(storage)&path=\(encodedPath)"

            let thumbPath = normalizedPath
                .replacingOccurrences(of: "DCIM/", with: "MISC/THM/")
                .replacingOccurrences(of: ".\(URL(fileURLWithPath: filename).pathExtension)", with: ".THM")
            let encodedThumb = thumbPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? thumbPath
            let thumbURL = mediaType == .photo
                ? downloadURL
                : "http://\(host)/v2?storage=\(storage)&path=\(encodedThumb)"

            items.append(DJIRemoteMediaItem(
                fileIndex: UInt32(items.count + 1),
                filename: filename,
                mediaType: mediaType,
                fileSizeBytes: 0,
                durationSeconds: 0,
                captureDate: parseCaptureDate(fromFilename: filename) ?? Date(),
                colorProfileHint: mediaType == .video ? .djiDLogMProbable : .none,
                downloadURLString: downloadURL,
                thumbnailURLString: thumbURL
            ))
        }
        return items
    }
}

/// Media type stored on a DJI Osmo Action 5 Pro camera.
public enum DJIRemoteMediaType: String, Codable, Equatable, Sendable {
    case video
    case photo
    case dngRaw

    public var badgeLabel: String {
        switch self {
        case .video: "VIDEO"
        case .photo: "JPG"
        case .dngRaw: "DNG"
        }
    }
}

/// A single photo or video discovered on the camera over Wi-Fi 6 (`192.168.2.1`).
public struct DJIRemoteMediaItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let fileIndex: UInt32
    public let filename: String
    public let mediaType: DJIRemoteMediaType
    public let fileSizeBytes: Int64
    public let durationSeconds: Double
    public let captureDate: Date
    public let resolutionLabel: String?
    public let colorProfileHint: LogProfileHint
    public let highlightTimestamps: [Double]
    public let downloadURLString: String
    public let thumbnailURLString: String?

    public init(
        id: String? = nil,
        fileIndex: UInt32,
        filename: String,
        mediaType: DJIRemoteMediaType,
        fileSizeBytes: Int64,
        durationSeconds: Double = 0,
        captureDate: Date = Date(),
        resolutionLabel: String? = nil,
        colorProfileHint: LogProfileHint = .none,
        highlightTimestamps: [Double] = [],
        downloadURLString: String,
        thumbnailURLString: String? = nil
    ) {
        self.id = id ?? "\(fileIndex)_\(filename)"
        self.fileIndex = fileIndex
        self.filename = filename
        self.mediaType = mediaType
        self.fileSizeBytes = fileSizeBytes
        self.durationSeconds = durationSeconds
        self.captureDate = captureDate
        self.resolutionLabel = resolutionLabel
        self.colorProfileHint = colorProfileHint
        self.highlightTimestamps = highlightTimestamps
        self.downloadURLString = downloadURLString
        self.thumbnailURLString = thumbnailURLString
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: max(0, fileSizeBytes), countStyle: .file)
    }

    public var formattedDuration: String? {
        guard mediaType == .video, durationSeconds > 0 else { return nil }
        return VideoClipMetadata.formatDuration(durationSeconds)
    }
}

/// Converts DJI camera highlight point-in-time markers (from BLE or DUML metadata) into Veyo Screening `VideoHighlightSegment`s
/// so they plug straight into `VideoHighlightPlanner` (`±15s` buffered lossless slimming).
public enum DJIHighlightBridge {
    /// Default window radius around each point-in-time Highlight tap (`±5s` core highlight, which `VideoHighlightPlanner`
    /// then pads with `±15s` safety handles during lossless slimming).
    public static let defaultMarkerHalfWindowSeconds: Double = 5.0

    public static func makeHighlightSegments(
        fromTimestamps timestamps: [Double],
        clipDuration: Double,
        halfWindowSeconds: Double = defaultMarkerHalfWindowSeconds
    ) -> [VideoHighlightSegment] {
        guard clipDuration.isFinite, clipDuration > 0.25 else { return [] }
        let safeHalf = max(0.5, halfWindowSeconds.isFinite ? halfWindowSeconds : defaultMarkerHalfWindowSeconds)
        let sorted = timestamps
            .filter { $0.isFinite && $0 >= 0 && $0 <= clipDuration }
            .sorted()

        return sorted.enumerated().map { index, ts in
            let start = max(0, ts - safeHalf)
            let end = min(clipDuration, max(start + 0.5, ts + safeHalf))
            return VideoHighlightSegment(
                startSeconds: start,
                endSeconds: end,
                label: "DJI Highlight #\(index + 1)"
            )
        }
    }
}
