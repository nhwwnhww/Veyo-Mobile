import Foundation
import Network

// MARK: - Connection Readiness Helper

public enum LANSyncConnectionHelper {
    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false

        func tryClaim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return false }
            resumed = true
            return true
        }
    }

    public static func waitUntilReady(
        _ connection: NWConnection,
        timeoutSeconds: TimeInterval = 10.0
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ResumeGate()
            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(max(0.1, timeoutSeconds)))
                guard !Task.isCancelled else { return }
                if gate.tryClaim() {
                    connection.cancel()
                    continuation.resume(throwing: LANSyncFramingError.connectionClosed)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.tryClaim() {
                        timeoutTask.cancel()
                        continuation.resume(returning: ())
                    }
                case .failed(let error):
                    if gate.tryClaim() {
                        timeoutTask.cancel()
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if gate.tryClaim() {
                        timeoutTask.cancel()
                        continuation.resume(throwing: LANSyncFramingError.connectionClosed)
                    }
                default:
                    break
                }
            }
        }
    }

    public static func remoteHostAndPort(from connection: NWConnection) -> (host: String, port: UInt16)? {
        if let path = connection.currentPath,
           case let .hostPort(host, port) = path.remoteEndpoint {
            let hostStr = sanitizeHost("\(host)")
            if !hostStr.isEmpty {
                return (hostStr, port.rawValue)
            }
        }
        if case let .hostPort(host, port) = connection.endpoint {
            let hostStr = sanitizeHost("\(host)")
            if !hostStr.isEmpty {
                return (hostStr, port.rawValue)
            }
        }
        return nil
    }

    public static func sanitizeHost(_ raw: String) -> String {
        if let percentIdx = raw.firstIndex(of: "%") {
            return String(raw[..<percentIdx])
        }
        return raw
    }
}

// MARK: - Remembered Peers Persistence

public enum LANSyncRememberedPeerStore {
    public static func load(key: String) -> [LANSyncRememberedPeer] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let peers = try? LANSyncFramer.makeDecoder().decode([LANSyncRememberedPeer].self, from: data) else {
            return []
        }
        return peers
    }

    public static func upsert(_ peer: LANSyncRememberedPeer, key: String, limit: Int = 20) {
        var peers = load(key: key)
        if let idx = peers.firstIndex(where: { $0.deviceID == peer.deviceID }) {
            peers[idx] = peer
        } else {
            peers.append(peer)
        }
        peers.sort { $0.lastSeen > $1.lastSeen }
        if peers.count > limit {
            peers = Array(peers.prefix(limit))
        }
        if let data = try? LANSyncFramer.makeEncoder().encode(peers) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Server-Side Chunked Media Streamer (256 KiB)

public enum LANSyncMediaChunkStreamer {
    public static func streamFile(
        at fileURL: URL,
        inResponseTo request: LANSyncFrameHeader,
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        sessionID: String?,
        resolvedAlbumSyncID: UUID?,
        over connection: NWConnection,
        onActivity: (@Sendable () -> Void)? = nil
    ) async throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let startOffset = min(request.offset ?? 0, totalBytes)
        let chunkSize = VeyoLANSyncConstants.mediaChunkSizeBytes
        let resolvedFilename = fileURL.lastPathComponent

        // Zero-byte files or resume offset already at EOF still emit one final chunk.
        if totalBytes == 0 || startOffset >= totalBytes {
            let chunkHeader = LANSyncFrameHeader(
                version: VeyoLANSyncConstants.maxProtocolVersion,
                kind: .mediaChunk,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: platform,
                projectID: request.projectID,
                albumSyncID: resolvedAlbumSyncID ?? request.albumSyncID,
                projectName: request.projectName,
                filename: resolvedFilename,
                payloadByteCount: 0,
                requestID: request.requestID,
                sessionID: sessionID,
                offset: startOffset,
                totalBytes: totalBytes,
                chunkIndex: 0,
                isFinalChunk: true
            )
            try await LANSyncFramer.send(header: chunkHeader, payload: Data(), over: connection)
            onActivity?()
            return
        }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        if startOffset > 0 {
            try handle.seek(toOffset: startOffset)
        }

        var cursor = startOffset
        var chunkIndex: UInt32 = 0

        while cursor < totalBytes {
            let chunkData: Data = try autoreleasepool {
                try handle.read(upToCount: chunkSize) ?? Data()
            }
            let currentOffset = cursor
            cursor += UInt64(chunkData.count)
            let isFinal = cursor >= totalBytes || chunkData.isEmpty

            let chunkHeader = LANSyncFrameHeader(
                version: VeyoLANSyncConstants.maxProtocolVersion,
                kind: .mediaChunk,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: platform,
                projectID: request.projectID,
                albumSyncID: resolvedAlbumSyncID ?? request.albumSyncID,
                projectName: request.projectName,
                filename: resolvedFilename,
                payloadByteCount: chunkData.count,
                requestID: request.requestID,
                sessionID: sessionID,
                offset: currentOffset,
                totalBytes: totalBytes,
                chunkIndex: chunkIndex,
                isFinalChunk: isFinal
            )
            try await LANSyncFramer.send(header: chunkHeader, payload: chunkData, over: connection)
            onActivity?()
            chunkIndex &+= 1
            if isFinal {
                break
            }
        }
    }
}

// MARK: - Client-Side Persistent Multiplexed VSP v3 Session

public struct LANSyncRemoteError: LocalizedError, Sendable {
    public let errorCode: String?
    public let message: String

    public init(errorCode: String?, message: String) {
        self.errorCode = errorCode
        self.message = message
    }

    public var errorDescription: String? {
        if let errorCode, !errorCode.isEmpty {
            return "[\(errorCode)] \(message)"
        }
        return message
    }
}

public actor LANSyncV3Session {
    public nonisolated let peerDeviceID: String
    public nonisolated let sessionID: String
    public nonisolated let endpoint: NWEndpoint
    public nonisolated let negotiatedVersion: Int
    public nonisolated let heartbeatMs: Int

    private let localDeviceID: String
    private let localDeviceName: String
    private let localPlatform: LANSyncPlatform
    private let connection: NWConnection
    private let onActivity: @Sendable (String) -> Void
    private let onDisconnect: @Sendable (String, ObjectIdentifier) -> Void

    private var singleWaiters: [String: CheckedContinuation<(LANSyncFrameHeader, Data), Error>] = [:]
    private var streamWaiters: [String: AsyncThrowingStream<(LANSyncFrameHeader, Data), Error>.Continuation] = [:]
    private var sendChain: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var lastActivityAt: Date = Date()
    private var closed: Bool = false

    public init(
        peerDeviceID: String,
        sessionID: String,
        endpoint: NWEndpoint,
        connection: NWConnection,
        negotiatedVersion: Int,
        heartbeatMs: Int,
        localDeviceID: String,
        localDeviceName: String,
        localPlatform: LANSyncPlatform,
        onActivity: @escaping @Sendable (String) -> Void,
        onDisconnect: @escaping @Sendable (String, ObjectIdentifier) -> Void
    ) {
        self.peerDeviceID = peerDeviceID
        self.sessionID = sessionID
        self.endpoint = endpoint
        self.connection = connection
        self.negotiatedVersion = negotiatedVersion
        self.heartbeatMs = max(1000, heartbeatMs)
        self.localDeviceID = localDeviceID
        self.localDeviceName = localDeviceName
        self.localPlatform = localPlatform
        self.onActivity = onActivity
        self.onDisconnect = onDisconnect
    }

    public func start() {
        guard !closed, readTask == nil else { return }
        lastActivityAt = Date()

        readTask = Task { [weak self] in
            guard let self else { return }
            await self.runReadLoop()
        }
        heartbeatTask = Task { [weak self] in
            guard let self else { return }
            await self.runHeartbeatLoop()
        }
    }

    public func isActive() -> Bool {
        !closed
    }

    public func sendRequest(
        _ rawHeader: LANSyncFrameHeader,
        payload: Data = Data()
    ) async throws -> (LANSyncFrameHeader, Data) {
        guard !closed else {
            throw LANSyncFramingError.connectionClosed
        }
        var header = rawHeader
        let reqID = header.requestID ?? UUID().uuidString
        header.requestID = reqID
        header.sessionID = header.sessionID ?? sessionID

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if closed {
                    continuation.resume(throwing: LANSyncFramingError.connectionClosed)
                    return
                }
                singleWaiters[reqID] = continuation
                enqueueSend(header: header, payload: payload, failRequestID: reqID)
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelSingleWaiter(requestID: reqID)
            }
        }
    }

    public func openMediaStream(
        _ rawHeader: LANSyncFrameHeader
    ) throws -> AsyncThrowingStream<(LANSyncFrameHeader, Data), Error> {
        guard !closed else {
            throw LANSyncFramingError.connectionClosed
        }
        var header = rawHeader
        let reqID = header.requestID ?? UUID().uuidString
        header.requestID = reqID
        header.sessionID = header.sessionID ?? sessionID

        var streamContinuation: AsyncThrowingStream<(LANSyncFrameHeader, Data), Error>.Continuation?
        let stream = AsyncThrowingStream<(LANSyncFrameHeader, Data), Error> { continuation in
            streamContinuation = continuation
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeStreamWaiter(requestID: reqID)
                }
            }
        }
        if let streamContinuation {
            streamWaiters[reqID] = streamContinuation
        }
        enqueueSend(header: header, payload: Data(), failRequestID: reqID)
        return stream
    }

    public func close() {
        closeInternal(error: LANSyncFramingError.connectionClosed)
    }

    // MARK: - Internal Loops

    private func enqueueSend(header: LANSyncFrameHeader, payload: Data, failRequestID: String?) {
        let previous = sendChain
        let conn = connection
        let peerID = peerDeviceID
        let activityCallback = onActivity
        sendChain = Task { [weak self] in
            if let previous {
                _ = await previous.value
            }
            do {
                try await LANSyncFramer.send(header: header, payload: payload, over: conn)
                activityCallback(peerID)
                await self?.recordActivity()
            } catch {
                await self?.handleSendFailure(error: error, requestID: failRequestID)
            }
        }
    }

    private func handleSendFailure(error: Error, requestID: String?) {
        if let requestID {
            if let waiter = singleWaiters.removeValue(forKey: requestID) {
                waiter.resume(throwing: error)
            }
            if let stream = streamWaiters.removeValue(forKey: requestID) {
                stream.finish(throwing: error)
            }
        }
        closeInternal(error: error)
    }

    private func cancelSingleWaiter(requestID: String) {
        if let waiter = singleWaiters.removeValue(forKey: requestID) {
            waiter.resume(throwing: CancellationError())
        }
    }

    private func removeStreamWaiter(requestID: String) {
        streamWaiters.removeValue(forKey: requestID)
    }

    private func recordActivity() {
        lastActivityAt = Date()
    }

    private func runReadLoop() async {
        let conn = connection
        while !closed {
            do {
                let (header, payload) = try await LANSyncFramer.receiveFrame(from: conn)
                lastActivityAt = Date()
                onActivity(peerDeviceID)
                await handleIncomingFrame(header: header, payload: payload)
            } catch {
                closeInternal(error: error)
                return
            }
        }
    }

    private func handleIncomingFrame(header: LANSyncFrameHeader, payload: Data) async {
        switch header.kind {
        case .ping:
            let pong = LANSyncFrameHeader(
                version: VeyoLANSyncConstants.maxProtocolVersion,
                kind: .pong,
                deviceID: localDeviceID,
                deviceName: localDeviceName,
                platform: localPlatform,
                requestID: header.requestID,
                sessionID: header.sessionID ?? sessionID
            )
            enqueueSend(header: pong, payload: Data(), failRequestID: nil)
            return

        case .pong:
            if let reqID = header.requestID,
               let waiter = singleWaiters.removeValue(forKey: reqID) {
                waiter.resume(returning: (header, payload))
            }
            return

        default:
            break
        }

        if let reqID = header.requestID {
            if let stream = streamWaiters[reqID] {
                stream.yield((header, payload))
                let isTerminal = header.kind == .error
                    || header.kind == .mediaFileData
                    || (header.kind == .mediaChunk && header.isFinalChunk == true)
                if isTerminal {
                    streamWaiters.removeValue(forKey: reqID)
                    stream.finish()
                }
                return
            }
            if let waiter = singleWaiters.removeValue(forKey: reqID) {
                waiter.resume(returning: (header, payload))
                return
            }
        }

        if singleWaiters.count == 1, let key = singleWaiters.keys.first,
           let waiter = singleWaiters.removeValue(forKey: key) {
            waiter.resume(returning: (header, payload))
            return
        }
        if streamWaiters.count == 1, let key = streamWaiters.keys.first,
           let stream = streamWaiters[key] {
            stream.yield((header, payload))
            let isTerminal = header.kind == .error
                || header.kind == .mediaFileData
                || (header.kind == .mediaChunk && header.isFinalChunk == true)
            if isTerminal {
                streamWaiters.removeValue(forKey: key)
                stream.finish()
            }
        }
    }

    private func runHeartbeatLoop() async {
        while !closed {
            do {
                try await Task.sleep(for: .milliseconds(heartbeatMs))
            } catch {
                return
            }
            if closed { return }
            let isStreamingMedia = !streamWaiters.isEmpty
            let timeout = isStreamingMedia
                ? VeyoLANSyncConstants.activeTransferHeartbeatTimeoutSeconds
                : VeyoLANSyncConstants.heartbeatTimeoutSeconds
            let elapsed = Date().timeIntervalSince(lastActivityAt)
            if elapsed >= timeout {
                closeInternal(error: LANSyncFramingError.connectionClosed)
                return
            }
            // Skip queueing extra pings while a large media stream is actively in flight so
            // single-loop servers aren't forced to interleave pongs during chunked file reads.
            if isStreamingMedia {
                continue
            }
            let ping = LANSyncFrameHeader(
                version: VeyoLANSyncConstants.maxProtocolVersion,
                kind: .ping,
                deviceID: localDeviceID,
                deviceName: localDeviceName,
                platform: localPlatform,
                requestID: UUID().uuidString,
                sessionID: sessionID
            )
            enqueueSend(header: ping, payload: Data(), failRequestID: nil)
        }
    }

    private func closeInternal(error: Error) {
        guard !closed else { return }
        closed = true

        heartbeatTask?.cancel()
        heartbeatTask = nil
        readTask?.cancel()
        readTask = nil
        sendChain?.cancel()
        sendChain = nil

        let pendingSingles = singleWaiters
        singleWaiters.removeAll()
        for (_, cont) in pendingSingles {
            cont.resume(throwing: error)
        }

        let pendingStreams = streamWaiters
        streamWaiters.removeAll()
        for (_, cont) in pendingStreams {
            cont.finish(throwing: error)
        }

        connection.cancel()
        onDisconnect(peerDeviceID, ObjectIdentifier(self))
    }
}

// MARK: - Client-Side Chunked .part Writer

public enum LANSyncChunkedDownloader {
    public static func partFileURL(for targetURL: URL) -> URL {
        URL(fileURLWithPath: targetURL.path + ".part")
    }

    public static func existingPartSize(for targetURL: URL) -> UInt64 {
        let partURL = partFileURL(for: targetURL)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: partURL.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 0 else {
            return 0
        }
        return size.uint64Value
    }

    public static func receiveToDisk(
        from stream: AsyncThrowingStream<(LANSyncFrameHeader, Data), Error>,
        targetURL: URL,
        initialOffset: UInt64
    ) async throws {
        let fm = FileManager.default
        let partURL = partFileURL(for: targetURL)
        var handle: FileHandle?
        var receivedFinal = false

        defer {
            try? handle?.close()
        }

        for try await (header, payload) in stream {
            switch header.kind {
            case .error:
                throw LANSyncRemoteError(
                    errorCode: header.errorCode,
                    message: header.message ?? "远端返回媒体传输错误"
                )

            case .mediaFileData:
                try payload.write(to: targetURL, options: [.atomic])
                try? fm.removeItem(at: partURL)
                return

            case .mediaChunk:
                let chunkOffset = header.offset ?? initialOffset
                if handle == nil {
                    if chunkOffset == 0 || !fm.fileExists(atPath: partURL.path) {
                        fm.createFile(atPath: partURL.path, contents: nil)
                    }
                    handle = try FileHandle(forWritingTo: partURL)
                }
                if let h = handle {
                    try h.seek(toOffset: chunkOffset)
                    if !payload.isEmpty {
                        try h.write(contentsOf: payload)
                    }
                }
                if header.isFinalChunk == true {
                    try handle?.synchronize()
                    try handle?.close()
                    handle = nil
                    if fm.fileExists(atPath: targetURL.path) {
                        try fm.removeItem(at: targetURL)
                    }
                    try fm.moveItem(at: partURL, to: targetURL)
                    receivedFinal = true
                    return
                }

            default:
                break
            }
        }

        if !receivedFinal {
            throw LANSyncFramingError.incompleteFrame
        }
    }
}
