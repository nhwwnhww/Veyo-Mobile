import Foundation
import ImageIO
import Network
import Photos
import UIKit
import UniformTypeIdentifiers
import VeyoMobileCore

struct MobileLANSyncPeer: Identifiable, Equatable {
    let id: String
    var serviceName: String
    var name: String
    var platform: LANSyncPlatform
    var endpoint: NWEndpoint
    var projects: [LANSyncProjectSummary]
    var lastSeen: Date
    var connectionState: LANSyncPeerConnectionState = .online
    var protocolVersion: Int = VeyoLANSyncConstants.protocolVersion
    var host: String? = nil
    var port: UInt16? = nil

    static func == (lhs: MobileLANSyncPeer, rhs: MobileLANSyncPeer) -> Bool {
        lhs.id == rhs.id &&
        lhs.serviceName == rhs.serviceName &&
        lhs.name == rhs.name &&
        lhs.platform == rhs.platform &&
        lhs.projects == rhs.projects &&
        lhs.connectionState == rhs.connectionState &&
        lhs.protocolVersion == rhs.protocolVersion
    }
}

@MainActor
final class MobileLANSyncManager: ObservableObject {
    @Published var isListening: Bool = false
    @Published var discoveredPeers: [MobileLANSyncPeer] = []
    @Published var isSyncing: Bool = false
    @Published var syncProgress: Double? = nil
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    var desktopPeers: [MobileLANSyncPeer] {
        discoveredPeers.filter { $0.platform.isDesktop }
    }

    let deviceID: String
    let deviceName: String

    var onProjectsDidUpdate: (() -> Void)?
    var onPresetsDidUpdate: (() -> Void)?
    var onPersonalModelsDidUpdate: (() -> Void)?

    private static let rememberedPeersKey = "com.veyo.mobile.lansync.rememberedPeers.v3"

    private let networkQueue = DispatchQueue(label: "com.veyo.mobile.lansync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var udpBeaconService: LANSyncUDPBeaconService?
    nonisolated(unsafe) private var listeningPort: UInt16 = 0
    private let listeningPortLock = NSLock()

    private var autoPushTask: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var suppressAutoPushUntil: Date = .distantPast
    private var presetSyncedPeerIDs: Set<String> = []
    private var personalModelSyncedPeerIDs: Set<String> = []
    private var activeMediaTransferCount: Int = 0

    private var activeSessions: [String: LANSyncV3Session] = [:]
    private var activeProbeKeys: Set<String> = []

    init() {
        let key = "com.veyo.mobile.lansync.deviceID"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            self.deviceID = saved
        } else {
            let newID = UUID().uuidString
            UserDefaults.standard.set(newID, forKey: key)
            self.deviceID = newID
        }
        self.deviceName = UIDevice.current.name
    }

    func start() {
        guard listener == nil else { return }
        startListener()
        startBrowser()
        startUDPBeacon()
        startPresenceMonitor()
        probeRememberedPeers()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        udpBeaconService?.stop()
        udpBeaconService = nil
        presenceTask?.cancel()
        presenceTask = nil
        setListeningPort(0)

        let sessions = activeSessions
        activeSessions.removeAll()
        for (_, session) in sessions {
            Task { await session.close() }
        }
        isListening = false
    }

    func refreshPeers() {
        errorMessage = nil
        browser?.cancel()
        browser = nil
        startBrowser()
        udpBeaconService?.broadcastNow()
        probeRememberedPeers()
        for peer in discoveredPeers {
            Task {
                await probePeer(
                    endpoint: peer.endpoint,
                    fallbackName: peer.name,
                    directHost: peer.host,
                    directPort: peer.port,
                    force: true
                )
            }
        }
    }

    /// Rebuilds NWListener and refreshes Bonjour/UDP broadcast/browser whenever the app returns to foreground.
    func handleAppDidBecomeActive() {
        if listener == nil || !isListening {
            listener?.cancel()
            listener = nil
            isListening = false
            setListeningPort(0)
            startListener()
        } else {
            udpBeaconService?.broadcastNow()
        }

        if !isSyncing {
            browser?.cancel()
            browser = nil
            startBrowser()

            udpBeaconService?.stop()
            udpBeaconService = nil
            startUDPBeacon()
        }

        probeRememberedPeers()
        for peer in discoveredPeers {
            Task {
                await probePeer(
                    endpoint: peer.endpoint,
                    fallbackName: peer.name,
                    directHost: peer.host,
                    directPort: peer.port,
                    force: true
                )
            }
        }
    }

    private func setListeningPort(_ port: UInt16) {
        listeningPortLock.lock()
        listeningPort = port
        listeningPortLock.unlock()
    }

    nonisolated private func currentListeningPort() -> UInt16 {
        listeningPortLock.lock()
        defer { listeningPortLock.unlock() }
        return listeningPort
    }

    private func beginMediaTransferKeepAlive() {
        activeMediaTransferCount += 1
        if activeMediaTransferCount == 1 {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    private func endMediaTransferKeepAlive() {
        activeMediaTransferCount = max(0, activeMediaTransferCount - 1)
        if activeMediaTransferCount == 0 {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: - Bonjour Listener, Browser, UDP 53540 Beacon & Presence

    private func startListener() {
        do {
            let params = NWParameters.veyoLANSyncTCP()
            let newListener = try NWListener(using: params)
            newListener.service = NWListener.Service(
                name: deviceName,
                type: VeyoLANSyncConstants.bonjourServiceType,
                txtRecord: VeyoLANSyncConstants.makeBonjourTXTRecord()
            )
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        if let port = newListener.port?.rawValue {
                            self.setListeningPort(port)
                            self.udpBeaconService?.broadcastNow()
                        }
                    case .waiting:
                        self.isListening = false
                    case .failed(let err):
                        self.isListening = false
                        self.setListeningPort(0)
                        self.errorMessage = "局域网服务异常：\(err.localizedDescription)"
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard let self, self.listener === newListener else { return }
                            self.listener?.cancel()
                            self.listener = nil
                            self.startListener()
                        }
                    case .cancelled:
                        self.isListening = false
                        self.setListeningPort(0)
                    default:
                        break
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.handleIncomingConnection(connection)
                }
            }
            newListener.start(queue: networkQueue)
            self.listener = newListener
        } catch {
            errorMessage = "无法启动局域网监听：\(error.localizedDescription)"
        }
    }

    private func startBrowser() {
        let params = NWParameters.veyoLANSyncTCP()
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: VeyoLANSyncConstants.bonjourServiceType,
            domain: nil
        )
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    if name == self.deviceName { continue }
                    if !self.discoveredPeers.contains(where: { $0.serviceName == name && $0.connectionState == .online }) {
                        Task { await self.probePeer(endpoint: result.endpoint, fallbackName: name) }
                    }
                }
                self.sortDiscoveredPeers()
            }
        }
        newBrowser.start(queue: networkQueue)
        self.browser = newBrowser
    }

    private func startUDPBeacon() {
        guard udpBeaconService == nil else { return }
        let localID = deviceID
        let localName = deviceName
        let service = LANSyncUDPBeaconService(
            queue: networkQueue,
            port: VeyoLANSyncConstants.udpBeaconPort,
            localDeviceID: localID,
            beaconProvider: { [weak self] in
                guard let self else { return nil }
                let port = self.currentListeningPort()
                guard port > 0 else { return nil }
                return LANSyncUDPBeacon(
                    deviceID: localID,
                    deviceName: localName,
                    platform: .iOS,
                    port: port
                )
            },
            onBeaconReceived: { [weak self] beacon, senderIP in
                Task { @MainActor [weak self] in
                    self?.handleUDPBeacon(beacon, senderIP: senderIP)
                }
            }
        )
        service.start()
        udpBeaconService = service
    }

    private func handleUDPBeacon(_ beacon: LANSyncUDPBeacon, senderIP: String) {
        guard beacon.deviceID != deviceID,
              let nwPort = NWEndpoint.Port(rawValue: beacon.port) else {
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(senderIP), port: nwPort)

        if let idx = discoveredPeers.firstIndex(where: { $0.id == beacon.deviceID }) {
            discoveredPeers[idx].lastSeen = Date()
            discoveredPeers[idx].host = senderIP
            discoveredPeers[idx].port = beacon.port
            if discoveredPeers[idx].connectionState == .online && activeSessions[beacon.deviceID] != nil {
                return
            }
        }

        Task {
            await probePeer(
                endpoint: endpoint,
                fallbackName: beacon.deviceName,
                directHost: senderIP,
                directPort: beacon.port
            )
        }
    }

    private func probeRememberedPeers() {
        let remembered = LANSyncRememberedPeerStore.load(key: Self.rememberedPeersKey)
        for peer in remembered where peer.deviceID != deviceID {
            guard let nwPort = NWEndpoint.Port(rawValue: peer.port) else { continue }
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(peer.host), port: nwPort)
            Task {
                await probePeer(
                    endpoint: endpoint,
                    fallbackName: peer.deviceName,
                    directHost: peer.host,
                    directPort: peer.port
                )
            }
        }
    }

    private func startPresenceMonitor() {
        presenceTask?.cancel()
        presenceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard let self else { return }
                self.evaluatePeerPresence()
            }
        }
    }

    private func evaluatePeerPresence() {
        let now = Date()
        let transferBusy = isSyncing || activeMediaTransferCount > 0
        var removedIDs: [String] = []

        for idx in discoveredPeers.indices {
            let elapsed = now.timeIntervalSince(discoveredPeers[idx].lastSeen)
            if transferBusy {
                continue
            }
            if elapsed >= VeyoLANSyncConstants.peerOfflineRemovalSeconds {
                removedIDs.append(discoveredPeers[idx].id)
            } else if elapsed >= VeyoLANSyncConstants.peerReconnectingThresholdSeconds {
                if discoveredPeers[idx].connectionState != .reconnecting {
                    discoveredPeers[idx].connectionState = .reconnecting
                    let peer = discoveredPeers[idx]
                    Task {
                        await self.probePeer(
                            endpoint: peer.endpoint,
                            fallbackName: peer.name,
                            directHost: peer.host,
                            directPort: peer.port,
                            force: true
                        )
                    }
                }
            }
        }

        if !removedIDs.isEmpty {
            let removedSet = Set(removedIDs)
            discoveredPeers.removeAll { removedSet.contains($0.id) }
            presetSyncedPeerIDs.subtract(removedSet)
            personalModelSyncedPeerIDs.subtract(removedSet)
            for id in removedIDs {
                if let session = activeSessions.removeValue(forKey: id) {
                    Task { await session.close() }
                }
            }
            sortDiscoveredPeers()
        }
    }

    private func touchPeerActivity(deviceID peerID: String) {
        guard !peerID.isEmpty else { return }
        if let idx = discoveredPeers.firstIndex(where: { $0.id == peerID }) {
            discoveredPeers[idx].lastSeen = Date()
            if discoveredPeers[idx].connectionState != .online {
                discoveredPeers[idx].connectionState = .online
            }
        }
    }

    // MARK: - Incoming Server Loop (VSP v3 Persistent + v2 Compatible)

    private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            var negotiatedVersion = VeyoLANSyncConstants.protocolVersion
            var activeSessionID: String?

            do {
                try await LANSyncConnectionHelper.waitUntilReady(connection)
                while true {
                    let (header, _) = try await LANSyncFramer.receiveFrame(from: connection)
                    self.touchPeerActivity(deviceID: header.deviceID)
                    if let sid = header.sessionID {
                        activeSessionID = sid
                    }

                    switch header.kind {
                    case .hello:
                        let summaries = self.buildLocalProjectSummaries()
                        let result = LANSyncHandshakeNegotiator.makeServerHelloReply(
                            for: header,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .iOS,
                            projects: summaries
                        )
                        negotiatedVersion = result.negotiatedVersion
                        activeSessionID = result.reply.sessionID
                        try await LANSyncFramer.send(header: result.reply, over: connection)
                        self.touchPeerActivity(deviceID: header.deviceID)

                    case .ping:
                        let pong = LANSyncFrameHeader(
                            version: negotiatedVersion,
                            kind: .pong,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .iOS,
                            requestID: header.requestID,
                            sessionID: header.sessionID ?? activeSessionID
                        )
                        try await LANSyncFramer.send(header: pong, over: connection)
                        self.touchPeerActivity(deviceID: header.deviceID)

                    case .pong:
                        break

                    case .requestProjectPack:
                        let all = ProjectStore.loadProjects()
                        let requestedAlbumSyncID = header.albumSyncID ?? header.handoffPack?.albumSyncID
                        let target: VeyoProject?
                        if header.projectID == nil && requestedAlbumSyncID == nil {
                            target = LANSyncAlbumRouter.resolve(
                                in: all,
                                projectID: nil,
                                albumSyncID: nil,
                                projectName: header.projectName,
                                idOf: \.id,
                                albumSyncIDOf: \.albumSyncID,
                                nameOf: \.name
                            ) ?? all.first
                        } else {
                            target = LANSyncAlbumRouter.resolve(
                                in: all,
                                projectID: header.projectID,
                                albumSyncID: requestedAlbumSyncID,
                                projectName: header.projectName,
                                idOf: \.id,
                                albumSyncIDOf: \.albumSyncID,
                                nameOf: \.name
                            )
                        }

                        if let project = target {
                            let pack = VeyoHandoffPack.build(from: project, sourceDeviceID: self.deviceID)
                            let reply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .projectPack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: project.id,
                                albumSyncID: project.albumSyncID,
                                projectName: project.name,
                                handoffPack: pack,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
                            )
                            try await LANSyncFramer.send(header: reply, over: connection)
                            self.markProjectSynced(
                                id: project.id,
                                deviceID: header.deviceID,
                                deviceName: header.deviceName,
                                platform: header.platform,
                                itemCount: project.entries.count
                            )
                        } else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: header.projectID,
                                albumSyncID: requestedAlbumSyncID,
                                message: all.isEmpty ? "手机端暂无可同步相册" : "手机端未找到匹配相册",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                        }

                    case .requestMediaFile:
                        let requestedName = (header.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !requestedName.isEmpty else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: header.filename,
                                message: "缺少请求的媒体文件名",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.badFrame.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                            continue
                        }

                        let allProjects = ProjectStore.loadProjects()
                        let matchedProject = LANSyncAlbumRouter.resolve(
                            in: allProjects,
                            projectID: header.projectID,
                            albumSyncID: header.albumSyncID,
                            projectName: header.projectName,
                            idOf: \.id,
                            albumSyncIDOf: \.albumSyncID,
                            nameOf: \.name
                        )

                        guard let project = matchedProject else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: requestedName,
                                message: "手机端未找到匹配相册",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                            continue
                        }

                        guard let entry = project.entries.first(where: {
                            $0.source.filename.caseInsensitiveCompare(requestedName) == .orderedSame
                        }) else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: project.id,
                                albumSyncID: project.albumSyncID,
                                filename: requestedName,
                                message: "相册「\(project.name)」中未找到原片：\(requestedName)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.mediaNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                            continue
                        }

                        self.beginMediaTransferKeepAlive()
                        defer { self.endMediaTransferKeepAlive() }

                        if negotiatedVersion >= VeyoLANSyncConstants.maxProtocolVersion {
                            let peerID = header.deviceID
                            let streamed = await Self.streamEntryAsChunks(
                                entry: entry,
                                request: header,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                sessionID: header.sessionID ?? activeSessionID,
                                resolvedAlbumSyncID: project.albumSyncID,
                                over: connection,
                                onActivity: { [weak self] in
                                    Task { @MainActor [weak self] in
                                        self?.touchPeerActivity(deviceID: peerID)
                                    }
                                }
                            )
                            if !streamed {
                                let err = LANSyncFrameHeader(
                                    version: negotiatedVersion,
                                    kind: .error,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .iOS,
                                    projectID: project.id,
                                    albumSyncID: project.albumSyncID,
                                    filename: requestedName,
                                    message: "无法读取原片：\(requestedName)",
                                    requestID: header.requestID,
                                    sessionID: header.sessionID ?? activeSessionID,
                                    errorCode: LANSyncErrorCode.ioError.rawValue
                                )
                                try await LANSyncFramer.send(header: err, over: connection)
                            }
                        } else {
                            if let data = await Self.loadOriginalMediaData(entry: entry) {
                                let reply = LANSyncFrameHeader(
                                    version: negotiatedVersion,
                                    kind: .mediaFileData,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .iOS,
                                    projectID: project.id,
                                    albumSyncID: project.albumSyncID,
                                    filename: entry.source.filename,
                                    payloadByteCount: data.count,
                                    requestID: header.requestID,
                                    sessionID: header.sessionID ?? activeSessionID
                                )
                                try await LANSyncFramer.send(header: reply, payload: data, over: connection)
                            } else {
                                let err = LANSyncFrameHeader(
                                    version: negotiatedVersion,
                                    kind: .error,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .iOS,
                                    projectID: project.id,
                                    albumSyncID: project.albumSyncID,
                                    filename: requestedName,
                                    message: "无法读取原片：\(requestedName)",
                                    requestID: header.requestID,
                                    sessionID: header.sessionID ?? activeSessionID,
                                    errorCode: LANSyncErrorCode.ioError.rawValue
                                )
                                try await LANSyncFramer.send(header: err, over: connection)
                            }
                        }

                    case .requestPreviewImage:
                        let requestedName = (header.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !requestedName.isEmpty else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: header.filename,
                                message: "缺少请求的照片文件名",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.badFrame.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                            continue
                        }

                        let allProjects = ProjectStore.loadProjects()
                        guard let project = LANSyncAlbumRouter.resolve(
                            in: allProjects,
                            projectID: header.projectID,
                            albumSyncID: header.albumSyncID,
                            projectName: header.projectName,
                            idOf: \.id,
                            albumSyncIDOf: \.albumSyncID,
                            nameOf: \.name
                        ) else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: header.projectID,
                                albumSyncID: header.albumSyncID,
                                filename: requestedName,
                                message: "手机端未找到匹配相册",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.albumNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                            continue
                        }

                        guard let entry = project.entries.first(where: {
                            $0.source.filename.caseInsensitiveCompare(requestedName) == .orderedSame
                        }) else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: project.id,
                                albumSyncID: project.albumSyncID,
                                filename: requestedName,
                                message: "相册中未找到照片：\(requestedName)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.mediaNotFound.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                            continue
                        }

                        if let jpeg = await Self.generatePreviewJPEG(for: entry), !jpeg.isEmpty {
                            let reply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .previewImageData,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: project.id,
                                albumSyncID: project.albumSyncID,
                                projectName: project.name,
                                filename: entry.source.filename,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
                            )
                            try await LANSyncFramer.send(header: reply, payload: jpeg, over: connection)
                        } else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: project.id,
                                albumSyncID: project.albumSyncID,
                                filename: requestedName,
                                message: "无法生成预览图：\(requestedName)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.ioError.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                        }

                    case .projectPack:
                        if let pack = header.handoffPack {
                            let msg = self.applyIncomingPack(
                                pack,
                                fromDeviceID: header.deviceID,
                                deviceName: header.deviceName,
                                platform: header.platform
                            )
                            let ack = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .ack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: pack.projectID,
                                albumSyncID: pack.effectiveAlbumSyncID,
                                message: msg,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
                            )
                            try await LANSyncFramer.send(header: ack, over: connection)
                        } else {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                message: "缺少相册同步包内容",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.badPayload.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                        }

                    case .syncPresets:
                        let incoming = header.presets ?? []
                        let local = PhotoPresetStore.loadUserPresets()
                        let result = PhotoPreset.mergeUserPresets(
                            local: local,
                            incomingSyncPresets: incoming
                        )
                        PhotoPresetStore.saveUserPresets(result.merged)
                        self.onPresetsDidUpdate?()
                        let activeCount = result.activePresets.count
                        let msg = "预设已合并：有效 \(activeCount) 个（新增 \(result.addedCount)、更新 \(result.updatedCount)、删除 \(result.deletedCount)）"
                        self.statusMessage = msg
                        let reply = LANSyncFrameHeader(
                            version: negotiatedVersion,
                            kind: .syncPresets,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .iOS,
                            presets: result.merged.map { $0.toLANSyncPreset() },
                            message: msg,
                            requestID: header.requestID,
                            sessionID: header.sessionID ?? activeSessionID
                        )
                        try await LANSyncFramer.send(header: reply, over: connection)

                    case .syncPersonalModels:
                        do {
                            let incoming = header.personalModels ?? []
                            let store = PersonalStyleModelStore()
                            let result = try store.mergeAndSave(remote: incoming)
                            self.onPersonalModelsDidUpdate?()
                            let msg = "风格模型已合并：共 \(result.mergedModels.count) 个（新增 \(result.addedCount)、更新 \(result.updatedCount)）"
                            if result.addedCount > 0 || result.updatedCount > 0 {
                                self.statusMessage = msg
                            }
                            let reply = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .syncPersonalModels,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                personalModels: result.mergedModels,
                                message: msg,
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID
                            )
                            try await LANSyncFramer.send(header: reply, over: connection)
                        } catch {
                            let err = LANSyncFrameHeader(
                                version: negotiatedVersion,
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                message: "iPhone 保存个人风格模型失败：\(error.localizedDescription)",
                                requestID: header.requestID,
                                sessionID: header.sessionID ?? activeSessionID,
                                errorCode: LANSyncErrorCode.ioError.rawValue
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                        }

                    default:
                        if negotiatedVersion < VeyoLANSyncConstants.maxProtocolVersion {
                            break
                        }
                    }

                    if negotiatedVersion < VeyoLANSyncConstants.maxProtocolVersion,
                       header.kind != .hello && header.kind != .requestProjectPack && header.kind != .requestMediaFile && header.kind != .requestPreviewImage && header.kind != .projectPack && header.kind != .syncPresets && header.kind != .syncPersonalModels {
                        break
                    }
                }
            } catch {
                // Connection closed normally
            }
            if negotiatedVersion < VeyoLANSyncConstants.maxProtocolVersion {
                try? await Task.sleep(for: .milliseconds(200))
            }
            connection.cancel()
        }
    }

    // MARK: - Outgoing Persistent VSP v3 Session Pool & Handshake

    private func probePeer(
        endpoint: NWEndpoint,
        fallbackName: String,
        directHost: String? = nil,
        directPort: UInt16? = nil,
        force: Bool = false
    ) async {
        let probeKey = directHost.map { "\($0):\(directPort ?? 0)" } ?? "\(endpoint)"
        if !force && activeProbeKeys.contains(probeKey) {
            return
        }
        activeProbeKeys.insert(probeKey)
        defer { activeProbeKeys.remove(probeKey) }

        let params = NWParameters.veyoLANSyncTCP()
        let connection = NWConnection(to: endpoint, using: params)
        connection.start(queue: networkQueue)
        var keepConnectionOpen = false
        defer {
            if !keepConnectionOpen {
                connection.cancel()
            }
        }

        do {
            try await LANSyncConnectionHelper.waitUntilReady(connection)
            let sessionID = UUID().uuidString
            let hello = LANSyncHandshakeNegotiator.makeClientHello(
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projects: buildLocalProjectSummaries(),
                sessionID: sessionID
            )
            try await LANSyncFramer.send(header: hello, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            guard reply.deviceID != deviceID else { return }

            let negotiatedVersion = (reply.kind == .helloAck || reply.version >= VeyoLANSyncConstants.maxProtocolVersion)
                ? VeyoLANSyncConstants.maxProtocolVersion
                : VeyoLANSyncConstants.protocolVersion

            let resolvedHostPort = LANSyncConnectionHelper.remoteHostAndPort(from: connection)
            let host = directHost ?? resolvedHostPort?.host
            let port = directPort ?? resolvedHostPort?.port
            let resolvedName = reply.deviceName.isEmpty ? fallbackName : reply.deviceName

            let peer = MobileLANSyncPeer(
                id: reply.deviceID,
                serviceName: fallbackName,
                name: resolvedName,
                platform: reply.platform,
                endpoint: endpoint,
                projects: reply.projects ?? [],
                lastSeen: Date(),
                connectionState: .online,
                protocolVersion: negotiatedVersion,
                host: host,
                port: port
            )
            if let idx = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
                discoveredPeers[idx] = peer
            } else {
                discoveredPeers.append(peer)
            }
            sortDiscoveredPeers()

            if let host, let port, port > 0 {
                LANSyncRememberedPeerStore.upsert(
                    LANSyncRememberedPeer(
                        deviceID: peer.id,
                        deviceName: peer.name,
                        platform: peer.platform,
                        host: host,
                        port: port,
                        lastSeen: Date()
                    ),
                    key: Self.rememberedPeersKey
                )
            }

            if negotiatedVersion >= VeyoLANSyncConstants.maxProtocolVersion {
                keepConnectionOpen = true
                let resolvedSessionID = reply.sessionID ?? sessionID
                let heartbeatMs = reply.heartbeatMs ?? VeyoLANSyncConstants.defaultHeartbeatMs
                await registerPersistentSession(
                    peerDeviceID: peer.id,
                    sessionID: resolvedSessionID,
                    endpoint: endpoint,
                    connection: connection,
                    negotiatedVersion: negotiatedVersion,
                    heartbeatMs: heartbeatMs
                )
            }

            if !presetSyncedPeerIDs.contains(peer.id) {
                presetSyncedPeerIDs.insert(peer.id)
                Task { await self.syncPresetsWithPeer(peer, silent: true) }
            }
            if !personalModelSyncedPeerIDs.contains(peer.id) {
                personalModelSyncedPeerIDs.insert(peer.id)
                Task { await self.syncPersonalModelsWithPeer(peer, silent: true) }
            }
        } catch {
            // Peer probe ignored
        }
    }

    private func registerPersistentSession(
        peerDeviceID: String,
        sessionID: String,
        endpoint: NWEndpoint,
        connection: NWConnection,
        negotiatedVersion: Int,
        heartbeatMs: Int
    ) async {
        if let old = activeSessions.removeValue(forKey: peerDeviceID) {
            await old.close()
        }
        let session = LANSyncV3Session(
            peerDeviceID: peerDeviceID,
            sessionID: sessionID,
            endpoint: endpoint,
            connection: connection,
            negotiatedVersion: negotiatedVersion,
            heartbeatMs: heartbeatMs,
            localDeviceID: deviceID,
            localDeviceName: deviceName,
            localPlatform: .iOS,
            onActivity: { [weak self] peerID in
                Task { @MainActor [weak self] in
                    self?.touchPeerActivity(deviceID: peerID)
                }
            },
            onDisconnect: { [weak self] peerID, sessionObjID in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let current = self.activeSessions[peerID],
                       ObjectIdentifier(current) == sessionObjID {
                        self.activeSessions.removeValue(forKey: peerID)
                    }
                }
            }
        )
        activeSessions[peerDeviceID] = session
        await session.start()
    }

    private func getOrConnectV3Session(for peer: MobileLANSyncPeer) async throws -> LANSyncV3Session? {
        if let existing = activeSessions[peer.id], await existing.isActive() {
            return existing
        }
        guard peer.protocolVersion >= VeyoLANSyncConstants.maxProtocolVersion else {
            return nil
        }

        let params = NWParameters.veyoLANSyncTCP()
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        var keepOpen = false
        defer {
            if !keepOpen { connection.cancel() }
        }

        try await LANSyncConnectionHelper.waitUntilReady(connection)
        let sessionID = UUID().uuidString
        let hello = LANSyncHandshakeNegotiator.makeClientHello(
            deviceID: deviceID,
            deviceName: deviceName,
            platform: .iOS,
            projects: buildLocalProjectSummaries(),
            sessionID: sessionID
        )
        try await LANSyncFramer.send(header: hello, over: connection)
        let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
        touchPeerActivity(deviceID: peer.id)

        if reply.kind == .helloAck || reply.version >= VeyoLANSyncConstants.maxProtocolVersion {
            keepOpen = true
            let resolvedSessionID = reply.sessionID ?? sessionID
            let heartbeatMs = reply.heartbeatMs ?? VeyoLANSyncConstants.defaultHeartbeatMs
            await registerPersistentSession(
                peerDeviceID: peer.id,
                sessionID: resolvedSessionID,
                endpoint: peer.endpoint,
                connection: connection,
                negotiatedVersion: VeyoLANSyncConstants.maxProtocolVersion,
                heartbeatMs: heartbeatMs
            )
            return activeSessions[peer.id]
        }
        return nil
    }

    private func sendFrameExpectingSingleReply(
        _ header: LANSyncFrameHeader,
        payload: Data = Data(),
        to peer: MobileLANSyncPeer
    ) async throws -> (LANSyncFrameHeader, Data) {
        if let session = try? await getOrConnectV3Session(for: peer) {
            do {
                let result = try await session.sendRequest(header, payload: payload)
                touchPeerActivity(deviceID: peer.id)
                return result
            } catch {
                await session.close()
                activeSessions.removeValue(forKey: peer.id)
                if let reconnected = try? await getOrConnectV3Session(for: peer) {
                    let result = try await reconnected.sendRequest(header, payload: payload)
                    touchPeerActivity(deviceID: peer.id)
                    return result
                }
            }
        }

        // Legacy v2 fallback
        let params = NWParameters.veyoLANSyncTCP()
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        try await LANSyncConnectionHelper.waitUntilReady(connection)
        try await LANSyncFramer.send(header: header, payload: payload, over: connection)
        touchPeerActivity(deviceID: peer.id)
        let reply = try await LANSyncFramer.receiveFrame(from: connection)
        touchPeerActivity(deviceID: peer.id)
        return reply
    }

    // MARK: - Outgoing Client Operations

    func pushProject(_ project: VeyoProject, to peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "正在推送「\(project.name)」到 \(peer.name)…"
        defer { isSyncing = false }

        let pack = VeyoHandoffPack.build(from: project, sourceDeviceID: deviceID)
        do {
            let frame = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: project.id,
                albumSyncID: project.albumSyncID,
                projectName: project.name,
                handoffPack: pack,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(frame, to: peer)
            if reply.kind == .ack {
                markProjectSynced(
                    id: project.id,
                    deviceID: peer.id,
                    deviceName: peer.name,
                    platform: peer.platform,
                    itemCount: project.entries.count
                )
                statusMessage = reply.message ?? "已推送到 \(peer.name)，请在 \(peer.platform.displayName) 上确认同步"
            } else {
                errorMessage = reply.message ?? "推送未完成"
            }
        } catch {
            errorMessage = "推送失败：\(error.localizedDescription)"
        }
    }

    func fetchSyncDiffPreview(for project: VeyoProject, with peer: MobileLANSyncPeer) async -> LANSyncDiffPreview? {
        errorMessage = nil
        let latestProject = ProjectStore.loadProjects().first(where: { $0.id == project.id }) ?? project
        do {
            let req = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: latestProject.id,
                albumSyncID: latestProject.albumSyncID,
                projectName: latestProject.name,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(req, to: peer)
            if reply.kind == .projectPack, let remotePack = reply.handoffPack,
               Self.packMatchesProject(remotePack, project: latestProject) {
                return VeyoHandoffPack.previewDiff(
                    localProject: latestProject,
                    remotePack: remotePack,
                    peerID: peer.id,
                    peerName: peer.name,
                    peerPlatform: peer.platform
                )
            }
            return VeyoHandoffPack.previewDiff(
                localProject: latestProject,
                remotePack: nil,
                peerID: peer.id,
                peerName: peer.name,
                peerPlatform: peer.platform
            )
        } catch {
            errorMessage = "获取差异预览失败：\(error.localizedDescription)"
            return nil
        }
    }

    func bidirectionalSyncProject(_ project: VeyoProject, with peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "1/2 正在从 \(peer.name) 拉取最新改动…"
        defer { isSyncing = false }

        var latestProject = ProjectStore.loadProjects().first(where: { $0.id == project.id }) ?? project
        var phoneUpdatedCount = 0
        var conflictCount = 0

        do {
            let req = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: latestProject.id,
                albumSyncID: latestProject.albumSyncID,
                projectName: latestProject.name,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(req, to: peer)
            if reply.kind == .projectPack, let remotePack = reply.handoffPack,
               Self.packMatchesProject(remotePack, project: latestProject) {
                let summary = VeyoHandoffPack.apply(
                    remotePack,
                    to: &latestProject,
                    newestWins: true,
                    localDeviceID: deviceID
                )
                phoneUpdatedCount = summary.totalUpdated
                conflictCount = summary.conflicts
                if phoneUpdatedCount > 0 {
                    suppressAutoPushUntil = Date().addingTimeInterval(2.0)
                    ProjectStore.saveProject(latestProject)
                    onProjectsDidUpdate?()
                }
            }
        } catch {
            // If peer has no project open yet, continue to push so peer can clone it
        }

        statusMessage = "2/2 正在将合并后的最新状态推送到 \(peer.name)…"
        let mergedPack = VeyoHandoffPack.build(from: latestProject, sourceDeviceID: deviceID)
        do {
            let frame = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: latestProject.id,
                albumSyncID: latestProject.albumSyncID,
                projectName: latestProject.name,
                handoffPack: mergedPack,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(frame, to: peer)
            if reply.kind == .ack {
                markProjectSynced(
                    id: latestProject.id,
                    deviceID: peer.id,
                    deviceName: peer.name,
                    platform: peer.platform,
                    itemCount: latestProject.entries.count
                )
                if phoneUpdatedCount > 0 {
                    let conflictSuffix = conflictCount > 0 ? "（自动解决 \(conflictCount) 处冲突）" : ""
                    statusMessage = "双向同步完成：手机更新 \(phoneUpdatedCount) 项\(conflictSuffix)，已同步到 \(peer.name)"
                } else {
                    statusMessage = "双向同步完成：已同步到 \(peer.name)"
                }
            } else {
                errorMessage = reply.message ?? "同步未完成"
            }
        } catch {
            errorMessage = "双向同步失败：\(error.localizedDescription)"
        }
    }

    /// Silently broadcasts local mobile edits (star ratings/grades) to ALL online LAN peers
    /// (macOS, Windows, iOS) after an 800ms debounce so all devices stay unified.
    func scheduleSilentAutoPush(project: VeyoProject) {
        guard Date() >= suppressAutoPushUntil, !isSyncing else { return }
        guard !discoveredPeers.isEmpty else { return }

        autoPushTask?.cancel()
        autoPushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isSyncing, Date() >= self.suppressAutoPushUntil else { return }
            let latestProject = ProjectStore.loadProjects().first(where: { $0.id == project.id }) ?? project
            let pack = VeyoHandoffPack.build(from: latestProject, sourceDeviceID: self.deviceID)
            let peers = self.discoveredPeers

            for peer in peers {
                guard !Task.isCancelled else { return }
                await self.silentPushPack(pack, project: latestProject, to: peer)
            }
        }
    }

    private func silentPushPack(_ pack: VeyoHandoffPack, project: VeyoProject, to peer: MobileLANSyncPeer) async {
        do {
            let frame = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: project.id,
                albumSyncID: project.albumSyncID,
                projectName: project.name,
                handoffPack: pack,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(frame, to: peer)
            if reply.kind == .ack {
                markProjectSynced(
                    id: project.id,
                    deviceID: peer.id,
                    deviceName: peer.name,
                    platform: peer.platform,
                    itemCount: project.entries.count
                )
            }
        } catch {
            // Silent failure when peer closes or leaves LAN
        }
    }

    func pullCurrentProject(from peer: MobileLANSyncPeer) async {
        await pullFullAlbum(from: peer)
    }

    /// One-click pull & auto-unify entire album: fetches project pack, automatically creates
    /// the local album if albumSyncID does not exist locally, pulls all missing original media files
    /// using VSP v3 256 KiB chunked streaming with `.part` resume and 2 retries (falling back to
    /// 2048px preview if unavailable), and applies all star ratings & grading params.
    func pullFullAlbum(from peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        syncProgress = 0
        statusMessage = "正在从 \(peer.name) 拉取相册索引…"
        beginMediaTransferKeepAlive()
        defer {
            endMediaTransferKeepAlive()
            isSyncing = false
            syncProgress = nil
        }

        do {
            let req = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(req, to: peer)
            guard reply.kind == .projectPack, let pack = reply.handoffPack else {
                errorMessage = reply.message ?? "未能从 \(peer.platform.displayName) 获取相册数据"
                return
            }
            await unifyAlbumLocally(pack: pack, from: peer)
        } catch {
            errorMessage = "拉取并统一相册失败：\(error.localizedDescription)"
        }
    }

    private func unifyAlbumLocally(
        pack: VeyoHandoffPack,
        from peer: MobileLANSyncPeer
    ) async {
        let projects = ProjectStore.loadProjects()
        let existingIndex = projects.firstIndex(where: { $0.albumSyncID == pack.effectiveAlbumSyncID })
            ?? projects.firstIndex(where: { $0.id == pack.projectID })
            ?? projects.firstIndex(where: { $0.name.caseInsensitiveCompare(pack.projectName) == .orderedSame })

        var project: VeyoProject
        if let existingIndex {
            project = projects[existingIndex]
        } else {
            let name = VeyoProject.validatedName(pack.projectName) ?? "\(peer.platform.displayName) 同步相册"
            let mode: ProjectWorkflowMode = pack.workflowMode.lowercased() == "video" ? .video : .photo
            project = VeyoProject(
                id: pack.projectID,
                albumSyncID: pack.effectiveAlbumSyncID,
                name: name,
                workflowMode: mode
            )
        }

        let existingFilenames = Set(project.entries.map { $0.source.filename.lowercased() })
        let missingItems = pack.items.filter { !existingFilenames.contains($0.filename.lowercased()) }

        var downloadedCount = 0
        var cachedCount = 0
        var failedCount = 0

        if !missingItems.isEmpty {
            let mediaDir = Self.syncedMediaDirectory(for: pack.effectiveAlbumSyncID)
            try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

            var bgTaskID: UIBackgroundTaskIdentifier = .invalid
            bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "VeyoLANSyncMediaPull") {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
            defer {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }

            let total = missingItems.count
            for (index, item) in missingItems.enumerated() {
                syncProgress = Double(index) / Double(max(1, total))
                let safeName = URL(fileURLWithPath: item.filename).lastPathComponent
                let localURL = mediaDir.appendingPathComponent(safeName.isEmpty ? "media_\(index)" : safeName)
                var isPreviewFallback = false

                if Self.hasNonEmptyFile(at: localURL) {
                    cachedCount += 1
                } else {
                    statusMessage = "正在拉取缺失原片 \(index + 1)/\(total)：\(item.filename)"
                    let allowPreviewFallback = item.assetType.lowercased() == "photo"
                    let outcome = await downloadSingleMediaWithRetriesAndFallback(
                        from: peer,
                        projectID: pack.projectID,
                        albumSyncID: pack.effectiveAlbumSyncID,
                        filename: item.filename,
                        to: localURL,
                        allowPreviewFallback: allowPreviewFallback
                    )
                    switch outcome {
                    case .original:
                        downloadedCount += 1
                    case .previewFallback:
                        downloadedCount += 1
                        isPreviewFallback = true
                    case .failed:
                        failedCount += 1
                        continue
                    }
                }

                let localFileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value
                let bookmark = SecurityScopedMediaResource.makeBookmark(for: localURL)
                let source = MediaSourceReference.fileBookmark(
                    bookmarkData: bookmark,
                    originalPath: localURL.path,
                    filename: item.filename,
                    relativePath: item.relativePath,
                    fileSizeBytes: item.fileSizeBytes ?? localFileSize,
                    folderBookmarkKey: nil
                )
                let assetType: MediaAssetType = item.assetType.lowercased() == "video" ? .video : .photo
                let entry = ProjectMediaEntry(
                    assetType: assetType,
                    source: source,
                    rating: 0,
                    grade: .default,
                    photoGrade: assetType == .photo ? PhotoGradeSettings() : nil,
                    cachedSpecBadge: isPreviewFallback ? "2048px 预览" : nil
                )
                project.entries.append(entry)
                if project.coverEntryID == nil {
                    project.coverEntryID = entry.id
                }
                if assetType == .photo,
                   let thumb = Self.makeThumbnailImage(from: localURL, maxPixelSize: 320) {
                    ProjectStore.saveThumbnail(thumb, projectID: project.id, entryID: entry.id)
                }
                // Persist incrementally so album item count updates live and progress survives interruption.
                ProjectStore.saveProject(project)
                onProjectsDidUpdate?()
            }
        }

        syncProgress = 1.0
        let summary = VeyoHandoffPack.apply(
            pack,
            to: &project,
            newestWins: true,
            localDeviceID: deviceID
        )
        if project.coverEntryID == nil {
            project.coverEntryID = project.entries.first?.id
        }
        project.recordSync(
            deviceID: peer.id,
            deviceName: peer.name,
            platform: peer.platform,
            itemCount: project.entries.count
        )
        project.updatedAt = Date()
        suppressAutoPushUntil = Date().addingTimeInterval(2.0)
        ProjectStore.saveProject(project)
        onProjectsDidUpdate?()

        var parts: [String] = []
        if downloadedCount > 0 { parts.append("拉取原片 \(downloadedCount)") }
        if cachedCount > 0 { parts.append("复用缓存 \(cachedCount)") }
        if summary.totalUpdated > 0 { parts.append("更新 \(summary.totalUpdated) 项评星/调色") }
        if failedCount > 0 { parts.append("失败 \(failedCount)") }
        let detail = parts.isEmpty ? "已是最新一致" : parts.joined(separator: "、")
        statusMessage = "已统一相册「\(project.name)」（\(detail)）"
    }

    private enum MediaDownloadOutcome {
        case original
        case previewFallback
        case failed
    }

    private func downloadSingleMediaWithRetriesAndFallback(
        from peer: MobileLANSyncPeer,
        projectID: UUID,
        albumSyncID: UUID,
        filename: String,
        to targetURL: URL,
        allowPreviewFallback: Bool
    ) async -> MediaDownloadOutcome {
        let maxAttempts = 3 // 1 initial + 2 retries

        for attempt in 1...maxAttempts {
            let resumeOffset = LANSyncChunkedDownloader.existingPartSize(for: targetURL)
            do {
                if let session = try await getOrConnectV3Session(for: peer) {
                    let req = LANSyncFrameHeader(
                        version: VeyoLANSyncConstants.maxProtocolVersion,
                        kind: .requestMediaFile,
                        deviceID: deviceID,
                        deviceName: deviceName,
                        platform: .iOS,
                        projectID: projectID,
                        albumSyncID: albumSyncID,
                        filename: filename,
                        requestID: UUID().uuidString,
                        offset: resumeOffset
                    )
                    let stream = try await session.openMediaStream(req)
                    try await LANSyncChunkedDownloader.receiveToDisk(
                        from: stream,
                        targetURL: targetURL,
                        initialOffset: resumeOffset
                    )
                    touchPeerActivity(deviceID: peer.id)
                    errorMessage = nil
                    return .original
                } else {
                    let req = LANSyncFrameHeader(
                        version: VeyoLANSyncConstants.protocolVersion,
                        kind: .requestMediaFile,
                        deviceID: deviceID,
                        deviceName: deviceName,
                        platform: .iOS,
                        projectID: projectID,
                        albumSyncID: albumSyncID,
                        filename: filename,
                        requestID: UUID().uuidString
                    )
                    let (reply, payload) = try await sendFrameExpectingSingleReply(req, to: peer)
                    if reply.kind == .mediaFileData, !payload.isEmpty {
                        try payload.write(to: targetURL, options: [.atomic])
                        errorMessage = nil
                        return .original
                    }
                    throw LANSyncRemoteError(
                        errorCode: reply.errorCode,
                        message: reply.message ?? "未能拉取原片：\(filename)"
                    )
                }
            } catch let remoteErr as LANSyncRemoteError {
                errorMessage = remoteErr.localizedDescription
                if remoteErr.errorCode == LANSyncErrorCode.albumNotFound.rawValue ||
                    remoteErr.errorCode == LANSyncErrorCode.mediaNotFound.rawValue {
                    break
                }
            } catch {
                errorMessage = "拉取原片重试 (\(attempt)/\(maxAttempts))：\(error.localizedDescription)"
                if let stale = activeSessions.removeValue(forKey: peer.id) {
                    await stale.close()
                }
            }

            if attempt < maxAttempts {
                try? await Task.sleep(for: .milliseconds(300 * attempt))
            }
        }

        if allowPreviewFallback {
            do {
                let prevReq = LANSyncFrameHeader(
                    version: peer.protocolVersion,
                    kind: .requestPreviewImage,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: .iOS,
                    projectID: projectID,
                    albumSyncID: albumSyncID,
                    filename: filename,
                    requestID: UUID().uuidString
                )
                let (prevReply, prevPayload) = try await sendFrameExpectingSingleReply(prevReq, to: peer)
                if prevReply.kind == .previewImageData, !prevPayload.isEmpty {
                    try prevPayload.write(to: targetURL, options: [.atomic])
                    try? FileManager.default.removeItem(at: LANSyncChunkedDownloader.partFileURL(for: targetURL))
                    return .previewFallback
                }
            } catch {
                errorMessage = "原片与预览图拉取均失败（\(filename)）：\(error.localizedDescription)"
            }
        }

        return .failed
    }

    func pullProjectWithPreviews(from peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        syncProgress = 0
        statusMessage = "正在从 \(peer.name) 获取相册索引…"
        beginMediaTransferKeepAlive()
        defer {
            endMediaTransferKeepAlive()
            isSyncing = false
            syncProgress = nil
        }

        do {
            let req = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(req, to: peer)
            guard reply.kind == .projectPack, let pack = reply.handoffPack else {
                errorMessage = reply.message ?? "未能从 \(peer.platform.displayName) 获取相册索引"
                return
            }

            let photoItems = pack.items.filter { $0.assetType.lowercased() == "photo" }
            guard !photoItems.isEmpty else {
                statusMessage = "\(peer.platform.displayName) 相册「\(pack.projectName)」暂无可拉取的照片预览图"
                return
            }

            let previewDir = Self.previewCacheDirectory(for: pack.effectiveAlbumSyncID)
            try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)

            struct SyncedPreviewRecord {
                let item: VeyoHandoffItem
                let localURL: URL
                let wasDownloaded: Bool
            }

            var syncedRecords: [SyncedPreviewRecord] = []
            syncedRecords.reserveCapacity(photoItems.count)

            let total = photoItems.count
            var downloadedCount = 0
            var cachedHitCount = 0
            var failedCount = 0

            for (index, item) in photoItems.enumerated() {
                syncProgress = Double(index) / Double(max(1, total))
                let safeFilename = Self.sanitizedPreviewFilename(for: item.filename)
                let localURL = previewDir.appendingPathComponent(safeFilename)

                if Self.hasNonEmptyFile(at: localURL) {
                    statusMessage = "正在校对已缓存预览图 \(index + 1)/\(total)…"
                    cachedHitCount += 1
                    syncedRecords.append(
                        SyncedPreviewRecord(item: item, localURL: localURL, wasDownloaded: false)
                    )
                    continue
                }

                statusMessage = "正在拉取预览图 \(index + 1)/\(total)…"
                let imgReq = LANSyncFrameHeader(
                    version: peer.protocolVersion,
                    kind: .requestPreviewImage,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: .iOS,
                    projectID: pack.projectID,
                    albumSyncID: pack.effectiveAlbumSyncID,
                    filename: item.filename,
                    requestID: UUID().uuidString
                )
                let (imgReply, imgPayload) = try await sendFrameExpectingSingleReply(imgReq, to: peer)
                if imgReply.kind == .previewImageData, !imgPayload.isEmpty {
                    try imgPayload.write(to: localURL, options: [.atomic])
                    downloadedCount += 1
                    syncedRecords.append(
                        SyncedPreviewRecord(item: item, localURL: localURL, wasDownloaded: true)
                    )
                } else {
                    failedCount += 1
                }
            }

            syncProgress = 1.0

            let projects = ProjectStore.loadProjects()
            let existingIndex = projects.firstIndex(where: { $0.albumSyncID == pack.effectiveAlbumSyncID })
                ?? projects.firstIndex(where: { $0.id == pack.projectID })
                ?? projects.firstIndex(where: {
                    $0.name.caseInsensitiveCompare(pack.projectName) == .orderedSame
                })

            var project: VeyoProject
            if let existingIndex {
                project = projects[existingIndex]
            } else {
                let name = VeyoProject.validatedName(pack.projectName) ?? "\(peer.platform.displayName) 同步相册"
                project = VeyoProject(
                    id: pack.projectID,
                    albumSyncID: pack.effectiveAlbumSyncID,
                    name: name,
                    workflowMode: .photo
                )
            }

            for record in syncedRecords {
                let item = record.item
                let localURL = record.localURL
                let localFileSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value
                let bookmark = SecurityScopedMediaResource.makeBookmark(for: localURL)
                let source = MediaSourceReference.fileBookmark(
                    bookmarkData: bookmark,
                    originalPath: localURL.path,
                    filename: item.filename,
                    relativePath: item.relativePath,
                    fileSizeBytes: item.fileSizeBytes ?? localFileSize,
                    folderBookmarkKey: nil
                )
                let clampedRating = max(0, min(5, item.rating))

                let entryID: UUID
                if let entryIdx = project.entries.firstIndex(where: {
                    $0.source.filename.caseInsensitiveCompare(item.filename) == .orderedSame
                }) {
                    project.entries[entryIdx].assetType = .photo
                    project.entries[entryIdx].source = source
                    project.entries[entryIdx].cachedSpecBadge = "2048px 预览"
                    entryID = project.entries[entryIdx].id
                } else {
                    let entry = ProjectMediaEntry(
                        assetType: .photo,
                        source: source,
                        rating: clampedRating,
                        grade: .default,
                        photoGrade: item.photoGrade?.toPhotoGradeSettings() ?? PhotoGradeSettings(),
                        editedAt: item.editedAt ?? pack.exportedAt,
                        ratingUpdatedAt: item.ratingUpdatedAt ?? (clampedRating > 0 ? (item.editedAt ?? pack.exportedAt) : nil),
                        gradeUpdatedAt: item.gradeUpdatedAt ?? ((item.photoGrade != nil) ? (item.editedAt ?? pack.exportedAt) : nil),
                        lastModifiedByDeviceID: item.lastModifiedByDeviceID ?? peer.id,
                        cachedSpecBadge: "2048px 预览"
                    )
                    project.entries.append(entry)
                    entryID = entry.id
                }

                if record.wasDownloaded || ProjectStore.loadThumbnail(projectID: project.id, entryID: entryID) == nil {
                    if let thumbImage = Self.makeThumbnailImage(from: localURL, maxPixelSize: 320) {
                        ProjectStore.saveThumbnail(thumbImage, projectID: project.id, entryID: entryID)
                    }
                }
            }

            _ = VeyoHandoffPack.apply(pack, to: &project, newestWins: true, localDeviceID: deviceID)
            if project.coverEntryID == nil {
                project.coverEntryID = project.entries.first?.id
            }
            project.recordSync(
                deviceID: peer.id,
                deviceName: peer.name,
                platform: peer.platform,
                itemCount: project.entries.count
            )
            project.updatedAt = Date()
            suppressAutoPushUntil = Date().addingTimeInterval(2.0)
            ProjectStore.saveProject(project)
            onProjectsDidUpdate?()

            var summaryParts: [String] = []
            if downloadedCount > 0 {
                summaryParts.append("新下载 \(downloadedCount)")
            }
            if cachedHitCount > 0 {
                summaryParts.append("复用缓存 \(cachedHitCount)")
            }
            if failedCount > 0 {
                summaryParts.append("失败 \(failedCount)")
            }
            let detail = summaryParts.isEmpty ? "无变更" : summaryParts.joined(separator: "、")
            statusMessage = "已同步「\(project.name)」预览图（\(detail)）"
        } catch {
            errorMessage = "拉取相册与预览图失败：\(error.localizedDescription)"
        }
    }

    func syncPresetsWithPeer(_ peer: MobileLANSyncPeer, silent: Bool = false) async {
        if !silent {
            isSyncing = true
            errorMessage = nil
            statusMessage = "正在与 \(peer.name) 同步自定义预设…"
        }
        defer {
            if !silent { isSyncing = false }
        }

        do {
            let localPresets = PhotoPresetStore.loadUserPresets()
            let request = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .syncPresets,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                presets: localPresets.map { $0.toLANSyncPreset() },
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(request, to: peer)
            if reply.kind == .syncPresets {
                let latestLocal = PhotoPresetStore.loadUserPresets()
                let result = PhotoPreset.mergeUserPresets(
                    local: latestLocal,
                    incomingSyncPresets: reply.presets ?? []
                )
                PhotoPresetStore.saveUserPresets(result.merged)
                onPresetsDidUpdate?()
                let hasChanges = result.addedCount > 0 || result.updatedCount > 0 || result.deletedCount > 0
                if hasChanges || !silent {
                    statusMessage = "预设同步完成：有效 \(result.activePresets.count) 个（新增 \(result.addedCount)、更新 \(result.updatedCount)、删除 \(result.deletedCount)）"
                }
            } else if reply.kind == .ack, !silent {
                statusMessage = reply.message ?? "已完成预设同步"
            } else if !silent {
                errorMessage = reply.message ?? "未能完成预设同步"
            }
        } catch {
            if !silent {
                errorMessage = "预设同步失败：\(error.localizedDescription)"
            }
        }
    }

    func syncPersonalModelsWithPeer(_ peer: MobileLANSyncPeer, silent: Bool = false) async {
        if !silent {
            isSyncing = true
            errorMessage = nil
            statusMessage = "正在与 \(peer.name) 同步个人风格模型…"
        }
        defer {
            if !silent { isSyncing = false }
        }

        do {
            let store = PersonalStyleModelStore()
            let localModels = store.loadAll()
            let request = LANSyncFrameHeader(
                version: peer.protocolVersion,
                kind: .syncPersonalModels,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                personalModels: localModels,
                requestID: UUID().uuidString
            )
            let (reply, _) = try await sendFrameExpectingSingleReply(request, to: peer)
            if reply.kind == .syncPersonalModels {
                let result = try store.mergeAndSave(remote: reply.personalModels ?? [])
                onPersonalModelsDidUpdate?()
                let hasChanges = result.addedCount > 0 || result.updatedCount > 0
                if hasChanges || !silent {
                    statusMessage = hasChanges
                        ? "风格模型同步完成：共 \(result.mergedModels.count) 个（新增 \(result.addedCount)、更新 \(result.updatedCount)）"
                        : "风格模型已是最新（共 \(result.mergedModels.count) 个）"
                }
            } else if reply.kind == .ack, !silent {
                statusMessage = reply.message ?? "已完成风格模型同步"
            } else if !silent {
                errorMessage = reply.message ?? "对端暂不支持风格模型同步"
            }
        } catch {
            if !silent {
                errorMessage = "风格模型同步失败：\(error.localizedDescription)"
            }
        }
    }

    func lastSyncDate(for peer: MobileLANSyncPeer, in projects: [VeyoProject]) -> Date? {
        projects.compactMap { $0.deviceSyncLedgers[peer.id]?.lastSyncedAt }.max()
    }

    func isProjectMatched(_ project: VeyoProject, on peer: MobileLANSyncPeer) -> Bool {
        peer.projects.contains { Self.summaryMatchesProject($0, project: project) }
    }

    // MARK: - Helpers

    private func sortDiscoveredPeers() {
        discoveredPeers.sort { lhs, rhs in
            if lhs.platform.isDesktop != rhs.platform.isDesktop {
                return lhs.platform.isDesktop
            }
            if lhs.platform != rhs.platform {
                return lhs.platform == .macOS
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    nonisolated private static func summaryMatchesProject(_ summary: LANSyncProjectSummary, project: VeyoProject) -> Bool {
        summary.effectiveAlbumSyncID == project.albumSyncID
            || summary.id == project.id
            || summary.name.caseInsensitiveCompare(project.name) == .orderedSame
    }

    nonisolated private static func packMatchesProject(_ pack: VeyoHandoffPack, project: VeyoProject) -> Bool {
        if pack.effectiveAlbumSyncID == project.albumSyncID || pack.projectID == project.id {
            return true
        }
        if pack.projectName.caseInsensitiveCompare(project.name) == .orderedSame {
            return true
        }
        let localNames = Set(project.entries.map { $0.source.filename.lowercased() })
        return pack.items.contains { localNames.contains($0.filename.lowercased()) }
    }

    private func buildLocalProjectSummaries() -> [LANSyncProjectSummary] {
        ProjectStore.loadProjects().map { project in
            let photoCount = project.entries.filter { $0.assetType == .photo }.count
            let videoCount = project.entries.filter { $0.assetType == .video }.count
            let ratedCount = project.entries.filter { $0.rating > 0 }.count
            let editedCount = project.entries.filter { entry in
                if entry.assetType == .photo {
                    return (entry.photoGrade?.isDefault == false) || entry.rating > 0
                }
                return !entry.grade.isDefault || entry.rating > 0
            }.count
            return LANSyncProjectSummary(
                id: project.id,
                albumSyncID: project.albumSyncID,
                name: project.name,
                photoCount: photoCount,
                videoCount: videoCount,
                ratedCount: ratedCount,
                editedCount: editedCount,
                updatedAt: project.updatedAt
            )
        }
    }

    private func markProjectSynced(
        id: UUID,
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        itemCount: Int
    ) {
        var projects = ProjectStore.loadProjects()
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].recordSync(
            deviceID: deviceID,
            deviceName: deviceName,
            platform: platform,
            itemCount: itemCount
        )
        ProjectStore.saveProject(projects[idx])
        onProjectsDidUpdate?()
    }

    private func applyIncomingPack(
        _ pack: VeyoHandoffPack,
        fromDeviceID: String,
        deviceName: String?,
        platform: LANSyncPlatform
    ) -> String {
        var projects = ProjectStore.loadProjects()
        let packNames = Set(pack.items.map { $0.filename.lowercased() })

        let bestIndex: Int? = projects.firstIndex(where: { $0.albumSyncID == pack.effectiveAlbumSyncID })
            ?? projects.firstIndex(where: { $0.id == pack.projectID })
            ?? projects.firstIndex(where: { $0.name.caseInsensitiveCompare(pack.projectName) == .orderedSame })
            ?? projects.indices
                .compactMap { idx -> (idx: Int, overlap: Int)? in
                    let count = projects[idx].entries.filter { packNames.contains($0.source.filename.lowercased()) }.count
                    return count > 0 ? (idx, count) : nil
                }
                .max(by: { $0.overlap < $1.overlap })?.idx

        let resolvedName = (deviceName?.isEmpty == false) ? deviceName! : platform.displayName

        guard let idx = bestIndex else {
            let name = VeyoProject.validatedName(pack.projectName) ?? "\(resolvedName) 同步相册"
            let mode: ProjectWorkflowMode = pack.workflowMode.lowercased() == "video" ? .video : .photo
            var newProject = VeyoProject(
                id: pack.projectID,
                albumSyncID: pack.effectiveAlbumSyncID,
                name: name,
                workflowMode: mode
            )
            newProject.recordSync(
                deviceID: fromDeviceID,
                deviceName: resolvedName,
                platform: platform,
                itemCount: 0
            )
            suppressAutoPushUntil = Date().addingTimeInterval(2.0)
            ProjectStore.saveProject(newProject)
            onProjectsDidUpdate?()

            if let peer = discoveredPeers.first(where: { $0.id == fromDeviceID }) {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.beginMediaTransferKeepAlive()
                    defer { self.endMediaTransferKeepAlive() }
                    await self.unifyAlbumLocally(pack: pack, from: peer)
                }
            }
            statusMessage = "已自动新建相册「\(name)」并开始拉取缺失原片…"
            return "手机端已自动建立相册「\(name)」并开始同步原片"
        }

        let summary = VeyoHandoffPack.apply(
            pack,
            to: &projects[idx],
            newestWins: true,
            localDeviceID: deviceID
        )
        let hadLedger = projects[idx].deviceSyncLedgers[fromDeviceID] != nil
        projects[idx].recordSync(
            deviceID: fromDeviceID,
            deviceName: resolvedName,
            platform: platform,
            itemCount: projects[idx].entries.count
        )

        if summary.unmatched > 0, let peer = discoveredPeers.first(where: { $0.id == fromDeviceID }) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.beginMediaTransferKeepAlive()
                defer { self.endMediaTransferKeepAlive() }
                await self.unifyAlbumLocally(pack: pack, from: peer)
            }
        }

        if summary.totalUpdated > 0 {
            suppressAutoPushUntil = Date().addingTimeInterval(2.0)
            ProjectStore.saveProject(projects[idx])
            onProjectsDidUpdate?()
            var detailParts: [String] = []
            if summary.ratingOnlyMerged > 0 {
                detailParts.append("仅星标合并 \(summary.ratingOnlyMerged)")
            }
            if summary.conflicts > 0 {
                detailParts.append("冲突已按最新时间解决 \(summary.conflicts)")
            }
            let extra = detailParts.isEmpty ? "" : "（\(detailParts.joined(separator: "、"))）"
            statusMessage = "已同步 \(resolvedName)「\(pack.projectName)」：更新 \(summary.updatedPhotos) 照片、\(summary.updatedVideos) 视频\(extra)"
            return "手机更新 \(summary.updatedPhotos) 张照片、\(summary.updatedVideos) 段视频\(extra)"
        } else {
            if !hadLedger {
                ProjectStore.saveProject(projects[idx])
                onProjectsDidUpdate?()
            }
            return "手机端已是最新"
        }
    }

    private final class DataBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    nonisolated private static func syncedMediaDirectory(for albumSyncID: UUID) -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents
            .appendingPathComponent("VeyoSyncedMedia", isDirectory: true)
            .appendingPathComponent(albumSyncID.uuidString, isDirectory: true)
    }

    nonisolated private static func previewCacheDirectory(for projectID: UUID) -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents
            .appendingPathComponent("VeyoSyncedPreviews", isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
    }

    nonisolated private static func sanitizedPreviewFilename(for originalFilename: String) -> String {
        let cleaned = originalFilename
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "preview" : cleaned
        return "\(base).jpg"
    }

    nonisolated private static func hasNonEmptyFile(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    nonisolated private static func makeThumbnailImage(from url: URL, maxPixelSize: Int) -> UIImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }
    }

    nonisolated private static func streamEntryAsChunks(
        entry: ProjectMediaEntry,
        request: LANSyncFrameHeader,
        deviceID: String,
        deviceName: String,
        sessionID: String?,
        resolvedAlbumSyncID: UUID,
        over connection: NWConnection,
        onActivity: (@Sendable () -> Void)? = nil
    ) async -> Bool {
        switch entry.source {
        case let .fileBookmark(bookmarkData, originalPath, _, _, _, _):
            var resolvedURL: URL?
            var needsStop = false
            if let bookmarkData {
                var isStale = false
                if let url = try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) {
                    needsStop = url.startAccessingSecurityScopedResource()
                    resolvedURL = url
                }
            }
            let targetURL = resolvedURL ?? URL(fileURLWithPath: originalPath)
            defer {
                if needsStop {
                    resolvedURL?.stopAccessingSecurityScopedResource()
                }
            }
            do {
                try await LANSyncMediaChunkStreamer.streamFile(
                    at: targetURL,
                    inResponseTo: request,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: .iOS,
                    sessionID: sessionID,
                    resolvedAlbumSyncID: resolvedAlbumSyncID,
                    over: connection,
                    onActivity: onActivity
                )
                return true
            } catch {
                return false
            }

        case let .photoLibrary(localIdentifier, filename):
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
            guard let asset = fetch.firstObject else { return false }
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primary = resources.first(where: {
                $0.type == .photo || $0.type == .video || $0.type == .alternatePhoto
            }) ?? resources.first else {
                return false
            }
            let safeName = URL(fileURLWithPath: filename).lastPathComponent
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("veyo_stream_\(UUID().uuidString)_\(safeName.isEmpty ? "media" : safeName)")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let exported: Bool = await withCheckedContinuation { continuation in
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                PHAssetResourceManager.default().writeData(for: primary, toFile: tempURL, options: options) { error in
                    continuation.resume(returning: error == nil)
                }
            }
            guard exported else { return false }
            do {
                try await LANSyncMediaChunkStreamer.streamFile(
                    at: tempURL,
                    inResponseTo: request,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: .iOS,
                    sessionID: sessionID,
                    resolvedAlbumSyncID: resolvedAlbumSyncID,
                    over: connection,
                    onActivity: onActivity
                )
                return true
            } catch {
                return false
            }
        }
    }

    nonisolated private static func generatePreviewJPEG(for entry: ProjectMediaEntry) async -> Data? {
        guard let rawData = await loadOriginalMediaData(entry: entry),
              let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest), mutableData.length > 0 else {
            return nil
        }
        return mutableData as Data
    }

    nonisolated private static func loadOriginalMediaData(entry: ProjectMediaEntry) async -> Data? {
        switch entry.source {
        case let .fileBookmark(bookmarkData, originalPath, _, _, _, _):
            var resolvedURL: URL?
            var needsStop = false
            if let bookmarkData {
                var isStale = false
                if let url = try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) {
                    needsStop = url.startAccessingSecurityScopedResource()
                    resolvedURL = url
                }
            }
            let targetURL = resolvedURL ?? URL(fileURLWithPath: originalPath)
            defer {
                if needsStop {
                    resolvedURL?.stopAccessingSecurityScopedResource()
                }
            }
            return try? Data(contentsOf: targetURL)

        case let .photoLibrary(localIdentifier, _):
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
            guard let asset = fetch.firstObject else { return nil }
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primary = resources.first(where: {
                $0.type == .photo || $0.type == .video || $0.type == .alternatePhoto
            }) ?? resources.first else {
                return nil
            }
            return await withCheckedContinuation { continuation in
                let buffer = DataBuffer()
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                PHAssetResourceManager.default().requestData(
                    for: primary,
                    options: options,
                    dataReceivedHandler: { chunk in
                        buffer.append(chunk)
                    },
                    completionHandler: { error in
                        let data = buffer.snapshot()
                        if error == nil, !data.isEmpty {
                            continuation.resume(returning: data)
                        } else {
                            continuation.resume(returning: nil)
                        }
                    }
                )
            }
        }
    }
}
