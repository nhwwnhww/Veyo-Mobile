import Darwin
import Foundation
import Network

// MARK: - Veyo LAN Sync Wire Protocol (VSP v3 / Bonjour _veyo-sync._tcp + UDP 53540)

public enum VeyoLANSyncConstants {
    public static let bonjourServiceType = "_veyo-sync._tcp"
    public static let protocolVersion = 2
    public static let minProtocolVersion = 2
    public static let maxProtocolVersion = 3
    public static let maxHeaderBytes: Int = 64 * 1024 * 1024

    public static let udpBeaconPort: UInt16 = 53540
    public static let udpBeaconMagic = "veyo-beacon-v3"
    public static let udpBeaconIntervalSeconds: TimeInterval = 4.0

    public static let defaultHeartbeatMs: Int = 5000
    public static let heartbeatTimeoutSeconds: TimeInterval = 35.0
    public static let activeTransferHeartbeatTimeoutSeconds: TimeInterval = 90.0
    public static let peerReconnectingThresholdSeconds: TimeInterval = 30.0
    public static let peerOfflineRemovalSeconds: TimeInterval = 120.0

    public static let mediaChunkSizeBytes: Int = 262_144 // 256 KiB

    public static let v3Capabilities: [String] = [
        "persistentStream",
        "chunkedMedia",
        "previewFallback",
        "resumeOffset",
        "heartbeat",
        "personalModels"
    ]

    public static func makeBonjourTXTRecord() -> NWTXTRecord {
        NWTXTRecord([
            "ver": "\(maxProtocolVersion)",
            "minVer": "\(minProtocolVersion)"
        ])
    }
}

public extension NWParameters {
    static func veyoLANSyncTCP() -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 4
        tcpOptions.connectionTimeout = 15
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        return params
    }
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

public enum LANSyncPeerConnectionState: String, Codable, Equatable, Sendable {
    case online
    case reconnecting
}

public enum LANSyncErrorCode: String, Codable, Equatable, Sendable {
    case albumNotFound = "ALBUM_NOT_FOUND"
    case mediaNotFound = "MEDIA_NOT_FOUND"
    case ioError = "IO_ERROR"
    case badFrame = "BAD_FRAME"
    case badPayload = "BAD_PAYLOAD"
    case unavailable = "UNAVAILABLE"
}

public struct LANSyncUDPBeacon: Codable, Equatable, Sendable {
    public var magic: String
    public var deviceID: String
    public var deviceName: String
    public var platform: LANSyncPlatform
    public var port: UInt16
    public var minVersion: Int
    public var maxVersion: Int
    public var capabilities: [String]

    public init(
        magic: String = VeyoLANSyncConstants.udpBeaconMagic,
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        port: UInt16,
        minVersion: Int = VeyoLANSyncConstants.minProtocolVersion,
        maxVersion: Int = VeyoLANSyncConstants.maxProtocolVersion,
        capabilities: [String] = VeyoLANSyncConstants.v3Capabilities
    ) {
        self.magic = magic
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.port = port
        self.minVersion = minVersion
        self.maxVersion = maxVersion
        self.capabilities = capabilities
    }

    public var isValid: Bool {
        magic == VeyoLANSyncConstants.udpBeaconMagic && !deviceID.isEmpty && port > 0
    }
}

public struct LANSyncRememberedPeer: Codable, Identifiable, Equatable, Sendable {
    public var deviceID: String
    public var deviceName: String
    public var platform: LANSyncPlatform
    public var host: String
    public var port: UInt16
    public var lastSeen: Date

    public var id: String { deviceID }

    public init(
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        host: String,
        port: UInt16,
        lastSeen: Date = Date()
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.host = host
        self.port = port
        self.lastSeen = lastSeen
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
    case helloAck
    case ping
    case pong
    case requestProjectPack
    case projectPack
    case requestMediaFile
    case mediaFileData
    case mediaChunk
    case ack
    case error
    case requestPreviewImage
    case previewImageData
    case syncPresets
    case syncPersonalModels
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
    public var albumSyncID: UUID?
    public var projectName: String?
    public var filename: String?
    public var handoffPack: VeyoHandoffPack?
    public var presets: [LANSyncPhotoPreset]? = nil
    public var personalModels: [PersonalStyleModel]? = nil
    public var message: String?
    public var payloadByteCount: Int

    // VSP v3 optional fields (strict camelCase; safely ignored by v2 peers)
    public var requestID: String?
    public var sessionID: String?
    public var minVersion: Int?
    public var maxVersion: Int?
    public var heartbeatMs: Int?
    public var capabilities: [String]?
    public var errorCode: String?
    public var offset: UInt64?
    public var totalBytes: UInt64?
    public var chunkIndex: UInt32?
    public var isFinalChunk: Bool?

    public init(
        version: Int = VeyoLANSyncConstants.protocolVersion,
        kind: LANSyncFrameKind,
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        projects: [LANSyncProjectSummary]? = nil,
        projectID: UUID? = nil,
        albumSyncID: UUID? = nil,
        projectName: String? = nil,
        filename: String? = nil,
        handoffPack: VeyoHandoffPack? = nil,
        presets: [LANSyncPhotoPreset]? = nil,
        personalModels: [PersonalStyleModel]? = nil,
        message: String? = nil,
        payloadByteCount: Int = 0,
        requestID: String? = nil,
        sessionID: String? = nil,
        minVersion: Int? = nil,
        maxVersion: Int? = nil,
        heartbeatMs: Int? = nil,
        capabilities: [String]? = nil,
        errorCode: String? = nil,
        offset: UInt64? = nil,
        totalBytes: UInt64? = nil,
        chunkIndex: UInt32? = nil,
        isFinalChunk: Bool? = nil
    ) {
        self.version = version
        self.kind = kind
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.projects = projects
        self.projectID = projectID
        self.albumSyncID = albumSyncID
        self.projectName = projectName
        self.filename = filename
        self.handoffPack = handoffPack
        self.presets = presets
        self.personalModels = personalModels
        self.message = message
        self.payloadByteCount = payloadByteCount
        self.requestID = requestID
        self.sessionID = sessionID
        self.minVersion = minVersion
        self.maxVersion = maxVersion
        self.heartbeatMs = heartbeatMs
        self.capabilities = capabilities
        self.errorCode = errorCode
        self.offset = offset
        self.totalBytes = totalBytes
        self.chunkIndex = chunkIndex
        self.isFinalChunk = isFinalChunk
    }
}

public enum LANSyncHandshakeNegotiator {
    public static func negotiatedVersion(for incomingHello: LANSyncFrameHeader) -> Int {
        let peerMax = max(incomingHello.version, incomingHello.maxVersion ?? incomingHello.version)
        return peerMax >= VeyoLANSyncConstants.maxProtocolVersion
            ? VeyoLANSyncConstants.maxProtocolVersion
            : VeyoLANSyncConstants.minProtocolVersion
    }

    /// Backwards-compatible client hello: always sends `version = 2` with `minVersion = 2`, `maxVersion = 3`.
    public static func makeClientHello(
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        projects: [LANSyncProjectSummary],
        requestID: String = UUID().uuidString,
        sessionID: String = UUID().uuidString
    ) -> LANSyncFrameHeader {
        LANSyncFrameHeader(
            version: VeyoLANSyncConstants.protocolVersion,
            kind: .hello,
            deviceID: deviceID,
            deviceName: deviceName,
            platform: platform,
            projects: projects,
            requestID: requestID,
            sessionID: sessionID,
            minVersion: VeyoLANSyncConstants.minProtocolVersion,
            maxVersion: VeyoLANSyncConstants.maxProtocolVersion,
            heartbeatMs: VeyoLANSyncConstants.defaultHeartbeatMs,
            capabilities: VeyoLANSyncConstants.v3Capabilities
        )
    }

    public static func makeServerHelloReply(
        for incomingHello: LANSyncFrameHeader,
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        projects: [LANSyncProjectSummary]
    ) -> (negotiatedVersion: Int, reply: LANSyncFrameHeader) {
        let negotiated = negotiatedVersion(for: incomingHello)
        if negotiated >= VeyoLANSyncConstants.maxProtocolVersion {
            let resolvedSessionID = incomingHello.sessionID ?? UUID().uuidString
            let reply = LANSyncFrameHeader(
                version: VeyoLANSyncConstants.maxProtocolVersion,
                kind: .helloAck,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: platform,
                projects: projects,
                requestID: incomingHello.requestID,
                sessionID: resolvedSessionID,
                minVersion: VeyoLANSyncConstants.minProtocolVersion,
                maxVersion: VeyoLANSyncConstants.maxProtocolVersion,
                heartbeatMs: VeyoLANSyncConstants.defaultHeartbeatMs,
                capabilities: VeyoLANSyncConstants.v3Capabilities
            )
            return (negotiated, reply)
        } else {
            let reply = LANSyncFrameHeader(
                version: VeyoLANSyncConstants.protocolVersion,
                kind: .hello,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: platform,
                projects: projects,
                requestID: incomingHello.requestID
            )
            return (negotiated, reply)
        }
    }
}

public enum LANSyncAlbumRouter {
    /// Dual-key lookup: matches `projectID` first, then falls back to `albumSyncID`
    /// (plus cross-key matching when one peer stored the sync UUID as its project ID).
    /// Only falls back to `projectName` when neither `projectID` nor `albumSyncID` was supplied.
    public static func resolve<T>(
        in items: [T],
        projectID: UUID?,
        albumSyncID: UUID?,
        projectName: String? = nil,
        idOf: (T) -> UUID,
        albumSyncIDOf: (T) -> UUID?,
        nameOf: ((T) -> String)? = nil
    ) -> T? {
        if let projectID, let match = items.first(where: { idOf($0) == projectID }) {
            return match
        }
        if let albumSyncID,
           let match = items.first(where: { (albumSyncIDOf($0) ?? idOf($0)) == albumSyncID }) {
            return match
        }
        if let projectID, let match = items.first(where: { albumSyncIDOf($0) == projectID }) {
            return match
        }
        if let albumSyncID, let match = items.first(where: { idOf($0) == albumSyncID }) {
            return match
        }
        if projectID == nil, albumSyncID == nil, let projectName, let nameOf,
           let match = items.first(where: { nameOf($0).caseInsensitiveCompare(projectName) == .orderedSame }) {
            return match
        }
        return nil
    }
}

public enum LANSyncFramingError: LocalizedError, Sendable {
    case invalidHeaderLength(Int)
    case connectionClosed
    case encodingFailed
    case incompleteFrame

    public var errorDescription: String? {
        switch self {
        case .invalidHeaderLength(let len):
            return "无效的同步帧长度：\(len)"
        case .connectionClosed:
            return "局域网连接已断开"
        case .encodingFailed:
            return "同步消息编码失败"
        case .incompleteFrame:
            return "同步帧数据不完整"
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

    public static func decodeFrame(from data: Data) throws -> (LANSyncFrameHeader, Data) {
        guard data.count >= 4 else {
            throw LANSyncFramingError.incompleteFrame
        }
        let headerLength: Int = data.withUnsafeBytes { raw in
            let value = raw.loadUnaligned(as: UInt32.self)
            return Int(UInt32(bigEndian: value))
        }
        guard headerLength > 0, headerLength <= VeyoLANSyncConstants.maxHeaderBytes else {
            throw LANSyncFramingError.invalidHeaderLength(headerLength)
        }
        let headerEnd = 4 + headerLength
        guard data.count >= headerEnd else {
            throw LANSyncFramingError.incompleteFrame
        }
        let headerData = data.subdata(in: 4..<headerEnd)
        let header = try makeDecoder().decode(LANSyncFrameHeader.self, from: headerData)
        let payloadEnd = headerEnd + max(0, header.payloadByteCount)
        guard data.count >= payloadEnd else {
            throw LANSyncFramingError.incompleteFrame
        }
        let payload = header.payloadByteCount > 0 ? data.subdata(in: headerEnd..<payloadEnd) : Data()
        return (header, payload)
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

// MARK: - UDP 53540 JSON Beacon Transceiver

public final class LANSyncUDPBeaconService: @unchecked Sendable {
    private let queue: DispatchQueue
    private let port: UInt16
    private let localDeviceID: String
    private let beaconProvider: @Sendable () -> LANSyncUDPBeacon?
    private let onBeaconReceived: @Sendable (LANSyncUDPBeacon, String) -> Void

    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var broadcastTimer: DispatchSourceTimer?

    public init(
        queue: DispatchQueue,
        port: UInt16 = VeyoLANSyncConstants.udpBeaconPort,
        localDeviceID: String,
        beaconProvider: @escaping @Sendable () -> LANSyncUDPBeacon?,
        onBeaconReceived: @escaping @Sendable (LANSyncUDPBeacon, String) -> Void
    ) {
        self.queue = queue
        self.port = port
        self.localDeviceID = localDeviceID
        self.beaconProvider = beaconProvider
        self.onBeaconReceived = onBeaconReceived
    }

    public func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    public func broadcastNow() {
        queue.async { [weak self] in
            self?.sendBeaconLocked()
        }
    }

    private func startLocked() {
        guard socketFD < 0 else { return }

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }

        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return
        }

        socketFD = fd

        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in
            self?.drainIncomingLocked()
        }
        reader.setCancelHandler {
            Darwin.close(fd)
        }
        reader.resume()
        readSource = reader

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + .milliseconds(400),
            repeating: VeyoLANSyncConstants.udpBeaconIntervalSeconds,
            leeway: .milliseconds(250)
        )
        timer.setEventHandler { [weak self] in
            self?.sendBeaconLocked()
        }
        timer.resume()
        broadcastTimer = timer
    }

    private func stopLocked() {
        broadcastTimer?.cancel()
        broadcastTimer = nil
        if let reader = readSource {
            readSource = nil
            socketFD = -1
            reader.cancel()
        } else if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
    }

    private func drainIncomingLocked() {
        guard socketFD >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var senderAddr = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bytesRead = withUnsafeMutablePointer(to: &senderAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.recvfrom(socketFD, &buffer, buffer.count, 0, sockPtr, &senderLen)
                }
            }
            if bytesRead <= 0 {
                break
            }
            let payload = Data(buffer.prefix(bytesRead))
            guard let beacon = try? LANSyncFramer.makeDecoder().decode(LANSyncUDPBeacon.self, from: payload),
                  beacon.isValid,
                  beacon.deviceID != localDeviceID else {
                continue
            }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = senderAddr.sin_addr
            guard inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let senderIP = String(decoding: ipBuf.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
            if !senderIP.isEmpty {
                onBeaconReceived(beacon, senderIP)
            }
        }
    }

    private func sendBeaconLocked() {
        guard socketFD >= 0, let beacon = beaconProvider(), beacon.isValid else { return }
        guard let data = try? LANSyncFramer.makeEncoder().encode(beacon) else { return }

        var destinations: [UInt32] = [INADDR_BROADCAST.bigEndian]
        for addr in Self.directedBroadcastAddresses() where !destinations.contains(addr) {
            destinations.append(addr)
        }

        for destIP in destinations {
            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = port.bigEndian
            dest.sin_addr = in_addr(s_addr: destIP)

            data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                withUnsafePointer(to: &dest) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        _ = Darwin.sendto(
                            socketFD,
                            base,
                            data.count,
                            0,
                            sockPtr,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
        }
    }

    private static func directedBroadcastAddresses() -> [UInt32] {
        var result: [UInt32] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return result
        }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }
            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  (flags & IFF_BROADCAST) != 0,
                  let addr = ifa.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET),
                  let dst = ifa.ifa_dstaddr,
                  dst.pointee.sa_family == sa_family_t(AF_INET) else {
                continue
            }
            let broadcastAddr = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            if broadcastAddr != 0 && !result.contains(broadcastAddr) {
                result.append(broadcastAddr)
            }
        }
        return result
    }
}
