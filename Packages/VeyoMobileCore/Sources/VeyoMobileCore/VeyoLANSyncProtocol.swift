import Foundation
import Network

// MARK: - Veyo LAN Sync Wire Protocol (Bonjour _veyo-sync._tcp)

public enum VeyoLANSyncConstants {
    public static let bonjourServiceType = "_veyo-sync._tcp"
    public static let protocolVersion = 2
    public static let maxHeaderBytes: Int = 64 * 1024 * 1024
}

public enum LANSyncPlatform: String, Codable, Sendable {
    case macOS
    case iOS
    case windows

    public var isDesktop: Bool {
        self == .macOS || self == .windows
    }

    public var displayName: String {
        switch self {
        case .macOS: "Mac"
        case .windows: "Windows"
        case .iOS: "iPhone"
        }
    }

    public var shortTag: String {
        switch self {
        case .macOS: "Mac"
        case .windows: "Win"
        case .iOS: "iPhone"
        }
    }

    public var systemImage: String {
        switch self {
        case .macOS: "laptopcomputer"
        case .windows: "desktopcomputer"
        case .iOS: "iphone"
        }
    }
}

public struct LANSyncProjectSummary: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var albumSyncID: UUID?
    public var name: String
    public var photoCount: Int
    public var videoCount: Int
    public var ratedCount: Int
    public var editedCount: Int
    public var updatedAt: Date

    public init(
        id: UUID,
        albumSyncID: UUID? = nil,
        name: String,
        photoCount: Int,
        videoCount: Int,
        ratedCount: Int,
        editedCount: Int,
        updatedAt: Date
    ) {
        self.id = id
        self.albumSyncID = albumSyncID
        self.name = name
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.ratedCount = ratedCount
        self.editedCount = editedCount
        self.updatedAt = updatedAt
    }

    public var effectiveAlbumSyncID: UUID { albumSyncID ?? id }
    public var totalMediaCount: Int { photoCount + videoCount }
}

public enum LANSyncFrameKind: String, Codable, Sendable {
    case hello
    case requestProjectPack
    case projectPack
    case requestMediaFile
    case mediaFileData
    case ack
    case error
    case requestPreviewImage
    case previewImageData
    case syncPresets
}

public struct LANSyncPhotoPreset: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var category: String
    public var updatedAt: Date
    public var grade: HandoffPhotoGrade
    public var isDeleted: Bool?

    public init(
        id: String,
        name: String,
        category: String,
        updatedAt: Date,
        grade: HandoffPhotoGrade,
        isDeleted: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.updatedAt = updatedAt
        self.grade = grade
        self.isDeleted = isDeleted
    }

    public var isTombstone: Bool { isDeleted == true }
}

public struct LANSyncFrameHeader: Codable, Sendable {
    public var version: Int
    public var kind: LANSyncFrameKind
    public var deviceID: String
    public var deviceName: String
    public var platform: LANSyncPlatform
    public var projects: [LANSyncProjectSummary]?
    public var projectID: UUID?
    public var projectName: String?
    public var filename: String?
    public var handoffPack: VeyoHandoffPack?
    public var presets: [LANSyncPhotoPreset]? = nil
    public var message: String?
    public var payloadByteCount: Int

    public init(
        version: Int = VeyoLANSyncConstants.protocolVersion,
        kind: LANSyncFrameKind,
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        projects: [LANSyncProjectSummary]? = nil,
        projectID: UUID? = nil,
        projectName: String? = nil,
        filename: String? = nil,
        handoffPack: VeyoHandoffPack? = nil,
        presets: [LANSyncPhotoPreset]? = nil,
        message: String? = nil,
        payloadByteCount: Int = 0
    ) {
        self.version = version
        self.kind = kind
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.projects = projects
        self.projectID = projectID
        self.projectName = projectName
        self.filename = filename
        self.handoffPack = handoffPack
        self.presets = presets
        self.message = message
        self.payloadByteCount = payloadByteCount
    }
}

public enum LANSyncFramingError: LocalizedError, Sendable {
    case invalidHeaderLength(Int)
    case connectionClosed
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidHeaderLength(let len):
            return "无效的同步帧长度：\(len)"
        case .connectionClosed:
            return "局域网连接已断开"
        case .encodingFailed:
            return "同步消息编码失败"
        }
    }
}

public enum LANSyncFramer {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encodeFrame(header: LANSyncFrameHeader, payload: Data = Data()) throws -> Data {
        var hdr = header
        hdr.payloadByteCount = payload.count
        let headerData = try makeEncoder().encode(hdr)
        guard headerData.count <= VeyoLANSyncConstants.maxHeaderBytes else {
            throw LANSyncFramingError.invalidHeaderLength(headerData.count)
        }
        var lengthBE = UInt32(headerData.count).bigEndian
        var frame = Data(capacity: 4 + headerData.count + payload.count)
        withUnsafeBytes(of: &lengthBE) { frame.append(contentsOf: $0) }
        frame.append(headerData)
        if !payload.isEmpty {
            frame.append(payload)
        }
        return frame
    }

    public static func send(
        header: LANSyncFrameHeader,
        payload: Data = Data(),
        over connection: NWConnection
    ) async throws {
        let frame = try encodeFrame(header: header, payload: payload)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            })
        }
    }

    public static func receiveFrame(from connection: NWConnection) async throws -> (LANSyncFrameHeader, Data) {
        let lengthData = try await receiveExact(byteCount: 4, from: connection)
        let headerLength: Int = lengthData.withUnsafeBytes { raw in
            let value = raw.loadUnaligned(as: UInt32.self)
            return Int(UInt32(bigEndian: value))
        }
        guard headerLength > 0, headerLength <= VeyoLANSyncConstants.maxHeaderBytes else {
            throw LANSyncFramingError.invalidHeaderLength(headerLength)
        }
        let headerData = try await receiveExact(byteCount: headerLength, from: connection)
        let header = try makeDecoder().decode(LANSyncFrameHeader.self, from: headerData)
        let payload: Data
        if header.payloadByteCount > 0 {
            payload = try await receiveExact(byteCount: header.payloadByteCount, from: connection)
        } else {
            payload = Data()
        }
        return (header, payload)
    }

    private static func receiveExact(byteCount: Int, from connection: NWConnection) async throws -> Data {
        var buffer = Data(capacity: byteCount)
        while buffer.count < byteCount {
            let remaining = byteCount - buffer.count
            let chunk = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: LANSyncFramingError.connectionClosed)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
            if chunk.isEmpty {
                throw LANSyncFramingError.connectionClosed
            }
            buffer.append(chunk)
        }
        return buffer
    }
}
