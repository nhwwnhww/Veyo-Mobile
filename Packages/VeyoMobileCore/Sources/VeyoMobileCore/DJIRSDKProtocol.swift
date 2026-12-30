import Foundation

/// GATT UUIDs for DJI Osmo Action 5 Pro / Action 4 / Action 6 / Pocket 3 BLE link.
public enum DJIBLEConstants {
    public static let serviceUUID = "FFF0"
    public static let notifyCharacteristicUUID = "FFF4"
    public static let writeCharacteristicUUID = "FFF5"
    /// Safe conservative BLE write chunk size below common MTU limits (avoids Action 5 Pro 517-byte stalls).
    public static let maxWriteChunkBytes = 180
}

/// Supported DJI handheld camera families sharing the R-SDK / DUML BLE link.
public enum DJICameraModel: String, Codable, CaseIterable, Equatable, Sendable {
    case osmoAction5Pro
    case osmoAction4
    case osmoAction6
    case osmoPocket3
    case osmoNano
    case unknown

    public var displayName: String {
        switch self {
        case .osmoAction5Pro: "DJI Osmo Action 5 Pro"
        case .osmoAction4: "DJI Osmo Action 4"
        case .osmoAction6: "DJI Osmo Action 6"
        case .osmoPocket3: "DJI Osmo Pocket 3"
        case .osmoNano: "DJI Osmo Nano"
        case .unknown: "DJI Osmo Camera"
        }
    }

    public static func infer(fromAdvertisedName name: String?, deviceIDPrefix: UInt16? = nil) -> DJICameraModel {
        if deviceIDPrefix == 0xFF44 {
            return .osmoAction5Pro
        }
        let lower = (name ?? "").lowercased()
        if lower.contains("action5") || lower.contains("action 5") || lower.contains("oa5") {
            return .osmoAction5Pro
        }
        if lower.contains("action6") || lower.contains("action 6") || lower.contains("oa6") {
            return .osmoAction6
        }
        if lower.contains("action4") || lower.contains("action 4") || lower.contains("oa4") {
            return .osmoAction4
        }
        if lower.contains("pocket3") || lower.contains("pocket 3") || lower.contains("op3") {
            return .osmoPocket3
        }
        if lower.contains("nano") {
            return .osmoNano
        }
        return .unknown
    }
}

/// DJI R-SDK shooting modes (`0x1D/0x02` & `0x1D/0x04`).
public enum DJICameraMode: UInt8, Codable, CaseIterable, Identifiable, Sendable {
    case slowMotion = 0x00
    case video = 0x01
    case timelapse = 0x02
    case photo = 0x05
    case hyperlapse = 0x0A
    case superNight = 0x28

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .video: "视频"
        case .photo: "拍照"
        case .superNight: "超级夜景"
        case .slowMotion: "慢动作"
        case .timelapse: "延时摄影"
        case .hyperlapse: "运动延时"
        }
    }

    public var systemImage: String {
        switch self {
        case .video: "video.fill"
        case .photo: "camera.fill"
        case .superNight: "moon.stars.fill"
        case .slowMotion: "tortoise.fill"
        case .timelapse: "timelapse"
        case .hyperlapse: "figure.run"
        }
    }

    public var isPhotoMode: Bool {
        self == .photo
    }
}

/// DJI R-SDK camera operational status (`0x1D/0x02` byte offset 1).
public enum DJICameraStatus: UInt8, Codable, Equatable, Sendable {
    case screenOff = 0x00
    case idle = 0x01
    case playback = 0x02
    case recordingOrShooting = 0x03
    case preRecording = 0x05
    case unknown = 0xFF

    public var displayName: String {
        switch self {
        case .screenOff: "息屏待机"
        case .idle: "就绪"
        case .playback: "回放中"
        case .recordingOrShooting: "录制中"
        case .preRecording: "预录制中"
        case .unknown: "未知状态"
        }
    }

    public var isRecording: Bool {
        self == .recordingOrShooting || self == .preRecording
    }
}

/// DJI R-SDK key codes (`0x00/0x11`).
public enum DJIRSDKKeyCode: UInt8, Sendable {
    case record = 0x01
    case highlight = 0x02
    case snapshot = 0x03
}

/// Live telemetry snapshot decoded from `0x1D/0x02` and `0x1D/0x06`.
public struct DJILiveCameraTelemetry: Codable, Equatable, Sendable {
    public var mode: DJICameraMode
    public var rawModeByte: UInt8
    public var status: DJICameraStatus
    public var resolutionCode: UInt8
    public var fpsIndex: UInt8
    public var recordTimeSeconds: Int
    public var freeStorageMB: UInt32
    public var photosRemaining: UInt32
    public var recordTimeRemainingSeconds: UInt32
    public var isAsleep: Bool
    public var batteryPercent: Int?
    public var modeDetailText: String?
    public var updatedAt: Date

    public init(
        mode: DJICameraMode = .video,
        rawModeByte: UInt8 = 0x01,
        status: DJICameraStatus = .idle,
        resolutionCode: UInt8 = 0,
        fpsIndex: UInt8 = 0,
        recordTimeSeconds: Int = 0,
        freeStorageMB: UInt32 = 0,
        photosRemaining: UInt32 = 0,
        recordTimeRemainingSeconds: UInt32 = 0,
        isAsleep: Bool = false,
        batteryPercent: Int? = nil,
        modeDetailText: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.mode = mode
        self.rawModeByte = rawModeByte
        self.status = status
        self.resolutionCode = resolutionCode
        self.fpsIndex = fpsIndex
        self.recordTimeSeconds = recordTimeSeconds
        self.freeStorageMB = freeStorageMB
        self.photosRemaining = photosRemaining
        self.recordTimeRemainingSeconds = recordTimeRemainingSeconds
        self.isAsleep = isAsleep
        self.batteryPercent = batteryPercent
        self.modeDetailText = modeDetailText
        self.updatedAt = updatedAt
    }

    public var formattedFreeStorage: String {
        if freeStorageMB >= 1024 {
            return String(format: "%.1f GB", Double(freeStorageMB) / 1024.0)
        }
        return "\(freeStorageMB) MB"
    }

    public var formattedRecordTimer: String {
        VideoClipMetadata.formatDuration(Double(max(0, recordTimeSeconds)))
    }

    public var formattedRemainingRecordTime: String {
        VideoClipMetadata.formatDuration(Double(recordTimeRemainingSeconds))
    }
}

/// Verified DJI R-SDK CRC-16 (ARC reflected `0xA001`, init `0x3AA3`) and CRC-32 (reflected `0xEDB88320`, init `0x00003AA3`).
public enum DJIRSDKCRC {
    public static let crc16Init: UInt16 = 0x3AA3
    public static let crc32Init: UInt32 = 0x00003AA3

    public static func crc16(_ data: Data) -> UInt16 {
        var crc = crc16Init
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc = crc32Init
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 0x00000001) != 0 {
                    crc = (crc >> 1) ^ 0xEDB88320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}

/// Decoded DJI R-SDK (`0xAA`) protocol frame.
public struct DJIRSDKFrame: Equatable, Sendable {
    public static let sof: UInt8 = 0xAA
    public static let minimumFrameLength = 18 // 12B header + 2B cmdSet/cmdID + 4B CRC32

    public let version: UInt8
    public let cmdType: UInt8
    public let encryption: UInt8
    public let sequence: UInt16
    public let cmdSet: UInt8
    public let cmdID: UInt8
    public let payload: Data

    public var isResponse: Bool {
        (cmdType & 0x20) != 0
    }

    public init(
        version: UInt8 = 0,
        cmdType: UInt8 = 0x01,
        encryption: UInt8 = 0,
        sequence: UInt16,
        cmdSet: UInt8,
        cmdID: UInt8,
        payload: Data = Data()
    ) {
        self.version = version
        self.cmdType = cmdType
        self.encryption = encryption
        self.sequence = sequence
        self.cmdSet = cmdSet
        self.cmdID = cmdID
        self.payload = payload
    }
}

/// Pure Swift DJI R-SDK (`0xAA`) frame encoder, command factory, and telemetry decoder.
public enum DJIRSDKCodec {
    public static func encode(_ frame: DJIRSDKFrame) -> Data {
        let totalLength = DJIRSDKFrame.minimumFrameLength + frame.payload.count
        let verLen: UInt16 = (UInt16(frame.version & 0x3F) << 10) | UInt16(totalLength & 0x03FF)

        var header = Data(capacity: 12)
        header.append(DJIRSDKFrame.sof)
        header.append(UInt8(verLen & 0xFF))
        header.append(UInt8((verLen >> 8) & 0xFF))
        header.append(frame.cmdType)
        header.append(frame.encryption)
        header.append(contentsOf: [0x00, 0x00, 0x00]) // 3-byte reserved
        header.append(UInt8(frame.sequence & 0xFF))
        header.append(UInt8((frame.sequence >> 8) & 0xFF))

        let headerCRC = DJIRSDKCRC.crc16(header)
        header.append(UInt8(headerCRC & 0xFF))
        header.append(UInt8((headerCRC >> 8) & 0xFF))

        var body = Data(capacity: totalLength)
        body.append(header)
        body.append(frame.cmdSet)
        body.append(frame.cmdID)
        body.append(frame.payload)

        let fullCRC = DJIRSDKCRC.crc32(body)
        body.append(UInt8(fullCRC & 0xFF))
        body.append(UInt8((fullCRC >> 8) & 0xFF))
        body.append(UInt8((fullCRC >> 16) & 0xFF))
        body.append(UInt8((fullCRC >> 24) & 0xFF))
        return body
    }

    public static func decodeSingleFrame(_ data: Data) -> DJIRSDKFrame? {
        guard data.count >= DJIRSDKFrame.minimumFrameLength,
              data[data.startIndex] == DJIRSDKFrame.sof else {
            return nil
        }
        let base = data.startIndex
        let verLen = UInt16(data[base + 1]) | (UInt16(data[base + 2]) << 8)
        let length = Int(verLen & 0x03FF)
        let version = UInt8((verLen >> 10) & 0x3F)
        guard length >= DJIRSDKFrame.minimumFrameLength, length <= data.count else {
            return nil
        }

        let headerSlice = data[base..<(base + 10)]
        let expectedCRC16 = UInt16(data[base + 10]) | (UInt16(data[base + 11]) << 8)
        guard DJIRSDKCRC.crc16(Data(headerSlice)) == expectedCRC16 else {
            return nil
        }

        let bodySlice = data[base..<(base + length - 4)]
        let crcOffset = base + length - 4
        let expectedCRC32 = UInt32(data[crcOffset])
            | (UInt32(data[crcOffset + 1]) << 8)
            | (UInt32(data[crcOffset + 2]) << 16)
            | (UInt32(data[crcOffset + 3]) << 24)
        guard DJIRSDKCRC.crc32(Data(bodySlice)) == expectedCRC32 else {
            return nil
        }

        let cmdType = data[base + 3]
        let encryption = data[base + 4]
        let seq = UInt16(data[base + 8]) | (UInt16(data[base + 9]) << 8)
        let cmdSet = data[base + 12]
        let cmdID = data[base + 13]
        let payload = Data(data[(base + 14)..<crcOffset])

        return DJIRSDKFrame(
            version: version,
            cmdType: cmdType,
            encryption: encryption,
            sequence: seq,
            cmdSet: cmdSet,
            cmdID: cmdID,
            payload: payload
        )
    }

    // MARK: - Command Builders

    /// `0x00/0x19` Connection Request (33-byte payload). `verifyMode`: `1` = first-time pair (camera prompts), `0` = already paired silent reconnect.
    public static func buildConnectionRequest(
        senderDeviceID: UInt32 = 0x5645594F, // "VEYO"
        macBytes: [UInt8] = [0x56, 0x45, 0x59, 0x4F, 0x05, 0x01],
        verifyMode: UInt8,
        verifyCode: UInt16 = 0x2026,
        seq: UInt16
    ) -> Data {
        var payload = Data(capacity: 33)
        appendLE(senderDeviceID, to: &payload)
        let clampedMAC = Array(macBytes.prefix(16))
        payload.append(UInt8(clampedMAC.count))
        payload.append(contentsOf: clampedMAC)
        if clampedMAC.count < 16 {
            payload.append(contentsOf: Array(repeating: UInt8(0), count: 16 - clampedMAC.count))
        }
        appendLE(UInt32(0), to: &payload) // firmware version 0
        payload.append(0x00) // reserved
        payload.append(verifyMode)
        appendLE(verifyCode, to: &payload)
        appendLE(UInt32(0), to: &payload) // reserved 4B

        return encode(DJIRSDKFrame(
            cmdType: 0x02,
            sequence: seq,
            cmdSet: 0x00,
            cmdID: 0x19,
            payload: payload
        ))
    }

    /// Phone's `0x00/0x19` Connection Response acknowledging camera's `verify_mode = 2` request so session settles.
    public static func buildConnectionResponse(
        senderDeviceID: UInt32 = 0x5645594F,
        returnCode: UInt8 = 0x00,
        seq: UInt16
    ) -> Data {
        var payload = Data(capacity: 9)
        payload.append(returnCode)
        appendLE(senderDeviceID, to: &payload)
        appendLE(UInt32(0), to: &payload)
        return encode(DJIRSDKFrame(
            cmdType: 0x20, // response bit set
            sequence: seq,
            cmdSet: 0x00,
            cmdID: 0x19,
            payload: payload
        ))
    }

    /// `0x00/0x00` Version Query.
    public static func buildVersionQuery(seq: UInt16) -> Data {
        encode(DJIRSDKFrame(cmdType: 0x02, sequence: seq, cmdSet: 0x00, cmdID: 0x00, payload: Data()))
    }

    /// `0x1D/0x05` Subscribe to camera status push (1–2 Hz).
    public static func buildStatusSubscribe(pushMode: UInt8 = 0x03, pushFrequencyHz: UInt8 = 2, seq: UInt16) -> Data {
        var payload = Data(capacity: 6)
        payload.append(pushMode)
        payload.append(pushFrequencyHz)
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        return encode(DJIRSDKFrame(cmdType: 0x01, sequence: seq, cmdSet: 0x1D, cmdID: 0x05, payload: payload))
    }

    /// `0x1D/0x03` Start/Stop recording (or shutter capture when in Photo mode).
    public static func buildRecordControl(deviceID: UInt32, start: Bool, seq: UInt16) -> Data {
        var payload = Data(capacity: 9)
        appendLE(deviceID, to: &payload)
        payload.append(start ? 0x00 : 0x01)
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        return encode(DJIRSDKFrame(cmdType: 0x02, sequence: seq, cmdSet: 0x1D, cmdID: 0x03, payload: payload))
    }

    /// `0x1D/0x04` Switch camera shooting mode.
    public static func buildModeSwitch(deviceID: UInt32, mode: DJICameraMode, seq: UInt16) -> Data {
        var payload = Data(capacity: 9)
        appendLE(deviceID, to: &payload)
        payload.append(mode.rawValue)
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        return encode(DJIRSDKFrame(cmdType: 0x02, sequence: seq, cmdSet: 0x1D, cmdID: 0x04, payload: payload))
    }

    /// `0x00/0x11` Key Report (Highlight `0x02`, Snapshot `0x03`, Record toggle `0x01`).
    public static func buildKeyReport(keyCode: DJIRSDKKeyCode, mode: UInt8 = 0x01, value: UInt16 = 0x0000, seq: UInt16) -> Data {
        var payload = Data(capacity: 4)
        payload.append(keyCode.rawValue)
        payload.append(mode)
        appendLE(value, to: &payload)
        return encode(DJIRSDKFrame(cmdType: 0x00, sequence: seq, cmdSet: 0x00, cmdID: 0x11, payload: payload))
    }

    /// `0x00/0x1A` Put camera into low-power sleep (`0x03`).
    public static func buildSleepCommand(seq: UInt16) -> Data {
        encode(DJIRSDKFrame(cmdType: 0x01, sequence: seq, cmdSet: 0x00, cmdID: 0x1A, payload: Data([0x03])))
    }

    /// `0x00/0x17` GPS Data Push from iPhone `CoreLocation` to Osmo Action 5 Pro for embedded telemetry overlay.
    public static func buildGPSDataPush(
        timestamp: Date,
        latitudeDegrees: Double,
        longitudeDegrees: Double,
        altitudeMeters: Double,
        speedNorthMS: Double,
        speedEastMS: Double,
        speedDownMS: Double = 0,
        satelliteCount: UInt8 = 12,
        seq: UInt16
    ) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: timestamp)
        let year = UInt32(comps.year ?? 2026)
        let month = UInt32(comps.month ?? 1)
        let day = UInt32(comps.day ?? 1)
        let hour = UInt32(comps.hour ?? 0)
        let minute = UInt32(comps.minute ?? 0)
        let second = UInt32(comps.second ?? 0)

        let yyyymmdd = year * 10000 + month * 100 + day
        let hhmmss = hour * 10000 + minute * 100 + second
        let latE7 = Int32(clamping: Int64((latitudeDegrees * 10_000_000.0).rounded()))
        let lonE7 = Int32(clamping: Int64((longitudeDegrees * 10_000_000.0).rounded()))
        let altMM = Int32(clamping: Int64((altitudeMeters * 1000.0).rounded()))
        let vN = Int16(clamping: Int64((speedNorthMS * 100.0).rounded()))
        let vE = Int16(clamping: Int64((speedEastMS * 100.0).rounded()))
        let vD = Int16(clamping: Int64((speedDownMS * 100.0).rounded()))

        var payload = Data(capacity: 29)
        appendLE(yyyymmdd, to: &payload)
        appendLE(hhmmss, to: &payload)
        appendLE(UInt32(bitPattern: latE7), to: &payload)
        appendLE(UInt32(bitPattern: lonE7), to: &payload)
        appendLE(UInt32(bitPattern: altMM), to: &payload)
        appendLE(UInt16(bitPattern: vN), to: &payload)
        appendLE(UInt16(bitPattern: vE), to: &payload)
        appendLE(UInt16(bitPattern: vD), to: &payload)
        payload.append(satelliteCount)
        payload.append(contentsOf: [0x01, 0x00]) // valid fix flag + reserved

        return encode(DJIRSDKFrame(cmdType: 0x00, sequence: seq, cmdSet: 0x00, cmdID: 0x17, payload: payload))
    }

    // MARK: - Telemetry Parsers

    /// Parses `0x1D/0x02` live camera status push payload.
    public static func parseStatusPush(payload: Data, existing: DJILiveCameraTelemetry = DJILiveCameraTelemetry()) -> DJILiveCameraTelemetry? {
        guard payload.count >= 29 else { return nil }
        let b = payload.startIndex
        let rawMode = payload[b + 0]
        let mode = DJICameraMode(rawValue: rawMode) ?? existing.mode
        let status = DJICameraStatus(rawValue: payload[b + 1]) ?? .unknown
        let resolution = payload[b + 2]
        let fpsIndex = payload[b + 3]
        let recordTime = Int(readUInt16LE(payload, offset: 5))
        let freeSD = readUInt32LE(payload, offset: 15)
        let photosLeft = readUInt32LE(payload, offset: 19)
        let recordTimeLeft = readUInt32LE(payload, offset: 23)
        let isAsleep = payload[b + 28] == 0x03
        let battery: Int? = payload.count > 37 ? min(100, max(0, Int(payload[b + 37]))) : existing.batteryPercent

        return DJILiveCameraTelemetry(
            mode: mode,
            rawModeByte: rawMode,
            status: status,
            resolutionCode: resolution,
            fpsIndex: fpsIndex,
            recordTimeSeconds: recordTime,
            freeStorageMB: freeSD,
            photosRemaining: photosLeft,
            recordTimeRemainingSeconds: recordTimeLeft,
            isAsleep: isAsleep,
            batteryPercent: battery,
            modeDetailText: existing.modeDetailText,
            updatedAt: Date()
        )
    }

    /// Parses `0x1D/0x06` human-readable mode details text (e.g. `"4K 60fps D-Log M"`).
    public static func parseModeDetailText(payload: Data) -> String? {
        guard !payload.isEmpty else { return nil }
        let printable = payload.filter { ($0 >= 0x20 && $0 <= 0x7E) || $0 == 0x0A }
        guard !printable.isEmpty, let str = String(data: printable, encoding: .utf8) else { return nil }
        let cleaned = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Splits a framed command into safe BLE chunks (`<= maxChunkBytes`).
    public static func chunkForBLE(_ data: Data, maxChunkBytes: Int = DJIBLEConstants.maxWriteChunkBytes) -> [Data] {
        let size = max(20, maxChunkBytes)
        guard data.count > size else { return [data] }
        var chunks: [Data] = []
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + size, data.endIndex)
            chunks.append(Data(data[offset..<end]))
            offset = end
        }
        return chunks
    }

    // MARK: - Helpers

    private static func appendLE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendLE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        let b = data.startIndex + offset
        return UInt16(data[b]) | (UInt16(data[b + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let b = data.startIndex + offset
        return UInt32(data[b])
            | (UInt32(data[b + 1]) << 8)
            | (UInt32(data[b + 2]) << 16)
            | (UInt32(data[b + 3]) << 24)
    }
}

/// Streaming reassembler for BLE `FFF4` notifications (handles fragmentation & skips interleaved `0x55` DUML frames).
public struct DJIRSDKStreamParser: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    public mutating func append(_ chunk: Data) -> [DJIRSDKFrame] {
        buffer.append(chunk)
        var frames: [DJIRSDKFrame] = []

        while true {
            guard let sofIdx = buffer.firstIndex(of: DJIRSDKFrame.sof) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }
            if sofIdx > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<sofIdx)
            }
            guard buffer.count >= 3 else { break }

            let verLen = UInt16(buffer[buffer.startIndex + 1]) | (UInt16(buffer[buffer.startIndex + 2]) << 8)
            let frameLen = Int(verLen & 0x03FF)
            if frameLen < DJIRSDKFrame.minimumFrameLength || frameLen > 1024 {
                // False SOF byte inside noise or DUML payload — skip one byte and resync.
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= frameLen else {
                // Wait for remaining BLE notification fragments.
                break
            }

            let candidate = Data(buffer.prefix(frameLen))
            if let decoded = DJIRSDKCodec.decodeSingleFrame(candidate) {
                frames.append(decoded)
                buffer.removeFirst(frameLen)
            } else {
                buffer.removeFirst()
            }
        }

        return frames
    }
}

/// Pure Swift 3-way pairing handshake state machine for DJI R-SDK (`0x00/0x19`).
public enum DJIPairingState: Equatable, Sendable {
    case disconnected
    case connecting
    case awaitingCameraConfirmation
    case paired(cameraDeviceID: UInt32)
    case rejected
    case failed(String)
}
