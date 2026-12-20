import Foundation
import ImageIO
import Network
import Photos
import UIKit
import VeyoMobileCore

struct MobileLANSyncPeer: Identifiable, Equatable {
    let id: String
    var serviceName: String
    var name: String
    var platform: LANSyncPlatform
    var endpoint: NWEndpoint
    var projects: [LANSyncProjectSummary]
    var lastSeen: Date

    static func == (lhs: MobileLANSyncPeer, rhs: MobileLANSyncPeer) -> Bool {
        lhs.id == rhs.id &&
        lhs.serviceName == rhs.serviceName &&
        lhs.name == rhs.name &&
        lhs.platform == rhs.platform &&
        lhs.projects == rhs.projects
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

    private let networkQueue = DispatchQueue(label: "com.veyo.mobile.lansync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var autoPushTask: Task<Void, Never>?
    private var suppressAutoPushUntil: Date = .distantPast
    private var presetSyncedPeerIDs: Set<String> = []
    private var activeMediaTransferCount: Int = 0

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
    }

    func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        isListening = false
    }

    func refreshPeers() {
        errorMessage = nil
        browser?.cancel()
        browser = nil
        startBrowser()
        for peer in discoveredPeers {
            Task { await probePeer(endpoint: peer.endpoint, fallbackName: peer.name) }
        }
    }

    /// Rebuilds NWListener and refreshes Bonjour broadcast/browser whenever the app returns to foreground.
    func handleAppDidBecomeActive() {
        listener?.cancel()
        listener = nil
        isListening = false
        startListener()

        browser?.cancel()
        browser = nil
        startBrowser()
        for peer in discoveredPeers {
            Task { await probePeer(endpoint: peer.endpoint, fallbackName: peer.name) }
        }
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

    // MARK: - Bonjour Listener & Browser

    private func startListener() {
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let newListener = try NWListener(using: params)
            newListener.service = NWListener.Service(
                name: deviceName,
                type: VeyoLANSyncConstants.bonjourServiceType
            )
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                    case .failed(let err):
                        self.isListening = false
                        self.errorMessage = "局域网服务异常：\(err.localizedDescription)"
                    case .cancelled:
                        self.isListening = false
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
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: VeyoLANSyncConstants.bonjourServiceType,
            domain: nil
        )
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var activeServiceNames: Set<String> = []
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    if name == self.deviceName { continue }
                    activeServiceNames.insert(name)
                    if !self.discoveredPeers.contains(where: { $0.serviceName == name }) {
                        Task { await self.probePeer(endpoint: result.endpoint, fallbackName: name) }
                    }
                }
                let removedIDs = Set(self.discoveredPeers.filter { !activeServiceNames.contains($0.serviceName) }.map(\.id))
                self.discoveredPeers.removeAll { !activeServiceNames.contains($0.serviceName) }
                self.presetSyncedPeerIDs.subtract(removedIDs)
                self.sortDiscoveredPeers()
            }
        }
        newBrowser.start(queue: networkQueue)
        self.browser = newBrowser
    }

    // MARK: - Incoming Server Loop

    private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            do {
                try await Self.waitUntilReady(connection)
                while true {
                    let (header, _) = try await LANSyncFramer.receiveFrame(from: connection)
                    switch header.kind {
                    case .hello:
                        let summaries = self.buildLocalProjectSummaries()
                        let reply = LANSyncFrameHeader(
                            kind: .hello,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .iOS,
                            projects: summaries
                        )
                        try await LANSyncFramer.send(header: reply, over: connection)

                    case .requestProjectPack:
                        let all = ProjectStore.loadProjects()
                        let target = self.findMatchingProject(
                            in: all,
                            projectID: header.projectID,
                            albumSyncID: header.handoffPack?.albumSyncID,
                            projectName: header.projectName
                        ) ?? all.first
                        if let project = target {
                            let pack = VeyoHandoffPack.build(from: project, sourceDeviceID: self.deviceID)
                            let reply = LANSyncFrameHeader(
                                kind: .projectPack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                projectID: project.id,
                                projectName: project.name,
                                handoffPack: pack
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
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                message: "手机端暂无可同步相册"
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                        }

                    case .requestMediaFile:
                        self.beginMediaTransferKeepAlive()
                        do {
                            if let projectID = header.projectID,
                               let filename = header.filename,
                               let data = await Self.loadOriginalMediaData(projectID: projectID, filename: filename) {
                                let reply = LANSyncFrameHeader(
                                    kind: .mediaFileData,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .iOS,
                                    projectID: projectID,
                                    filename: filename,
                                    payloadByteCount: data.count
                                )
                                try await LANSyncFramer.send(header: reply, payload: data, over: connection)
                            } else {
                                let err = LANSyncFrameHeader(
                                    kind: .error,
                                    deviceID: self.deviceID,
                                    deviceName: self.deviceName,
                                    platform: .iOS,
                                    filename: header.filename,
                                    message: "无法读取原片：\(header.filename ?? "")"
                                )
                                try await LANSyncFramer.send(header: err, over: connection)
                            }
                        } catch {
                            self.endMediaTransferKeepAlive()
                            throw error
                        }
                        self.endMediaTransferKeepAlive()

                    case .projectPack:
                        if let pack = header.handoffPack {
                            let msg = self.applyIncomingPack(
                                pack,
                                fromDeviceID: header.deviceID,
                                deviceName: header.deviceName,
                                platform: header.platform
                            )
                            let ack = LANSyncFrameHeader(
                                kind: .ack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                message: msg
                            )
                            try await LANSyncFramer.send(header: ack, over: connection)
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
                            kind: .syncPresets,
                            deviceID: self.deviceID,
                            deviceName: self.deviceName,
                            platform: .iOS,
                            presets: result.merged.map { $0.toLANSyncPreset() },
                            message: msg
                        )
                        try await LANSyncFramer.send(header: reply, over: connection)

                    default:
                        break
                    }
                    if header.kind != .hello && header.kind != .requestProjectPack && header.kind != .requestMediaFile && header.kind != .projectPack && header.kind != .syncPresets {
                        break
                    }
                }
            } catch {
                // Connection closed normally
            }
            // Delay closing connection by 200ms after contentProcessed so Windows/Qt sockets finish draining response frames.
            try? await Task.sleep(for: .milliseconds(200))
            connection.cancel()
        }
    }

    // MARK: - Outgoing Client Operations

    private func probePeer(endpoint: NWEndpoint, fallbackName: String) async {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let hello = LANSyncFrameHeader(
                kind: .hello,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projects: buildLocalProjectSummaries()
            )
            try await LANSyncFramer.send(header: hello, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            guard reply.deviceID != deviceID else { return }

            let peer = MobileLANSyncPeer(
                id: reply.deviceID,
                serviceName: fallbackName,
                name: reply.deviceName.isEmpty ? fallbackName : reply.deviceName,
                platform: reply.platform,
                endpoint: endpoint,
                projects: reply.projects ?? [],
                lastSeen: Date()
            )
            if let idx = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
                discoveredPeers[idx] = peer
            } else {
                discoveredPeers.append(peer)
            }
            sortDiscoveredPeers()
            if !presetSyncedPeerIDs.contains(peer.id) {
                presetSyncedPeerIDs.insert(peer.id)
                Task { await self.syncPresetsWithPeer(peer, silent: true) }
            }
        } catch {
            // Peer probe ignored
        }
    }

    func pushProject(_ project: VeyoProject, to peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "正在推送「\(project.name)」到 \(peer.name)…"
        defer { isSyncing = false }

        let pack = VeyoHandoffPack.build(from: project, sourceDeviceID: deviceID)
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let frame = LANSyncFrameHeader(
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: project.id,
                projectName: project.name,
                handoffPack: pack
            )
            try await LANSyncFramer.send(header: frame, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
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
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let req = LANSyncFrameHeader(
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: latestProject.id,
                projectName: latestProject.name
            )
            try await LANSyncFramer.send(header: req, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)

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
            let params1 = NWParameters.tcp
            params1.includePeerToPeer = true
            let pullConn = NWConnection(to: peer.endpoint, using: params1)
            pullConn.start(queue: networkQueue)
            defer { pullConn.cancel() }

            try await Self.waitUntilReady(pullConn)
            let req = LANSyncFrameHeader(
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: latestProject.id,
                projectName: latestProject.name
            )
            try await LANSyncFramer.send(header: req, over: pullConn)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: pullConn)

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
        let params2 = NWParameters.tcp
        params2.includePeerToPeer = true
        let pushConn = NWConnection(to: peer.endpoint, using: params2)
        pushConn.start(queue: networkQueue)
        defer { pushConn.cancel() }

        do {
            try await Self.waitUntilReady(pushConn)
            let frame = LANSyncFrameHeader(
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: latestProject.id,
                projectName: latestProject.name,
                handoffPack: mergedPack
            )
            try await LANSyncFramer.send(header: frame, over: pushConn)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: pushConn)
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
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let frame = LANSyncFrameHeader(
                kind: .projectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                projectID: project.id,
                projectName: project.name,
                handoffPack: pack
            )
            try await LANSyncFramer.send(header: frame, over: connection)
            if let (reply, _) = try? await LANSyncFramer.receiveFrame(from: connection), reply.kind == .ack {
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
    /// (falling back to 2048px preview if unavailable), and applies all star ratings & grading params.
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

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let req = LANSyncFrameHeader(
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS
            )
            try await LANSyncFramer.send(header: req, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
            guard reply.kind == .projectPack, let pack = reply.handoffPack else {
                errorMessage = reply.message ?? "未能从 \(peer.platform.displayName) 获取相册数据"
                return
            }
            await unifyAlbumLocally(pack: pack, from: peer, reusing: connection)
        } catch {
            errorMessage = "拉取并统一相册失败：\(error.localizedDescription)"
        }
    }

    private func unifyAlbumLocally(
        pack: VeyoHandoffPack,
        from peer: MobileLANSyncPeer,
        reusing existingConnection: NWConnection? = nil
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

            let connection: NWConnection
            let ownsConnection: Bool
            if let existingConnection {
                connection = existingConnection
                ownsConnection = false
            } else {
                let params = NWParameters.tcp
                params.includePeerToPeer = true
                connection = NWConnection(to: peer.endpoint, using: params)
                connection.start(queue: networkQueue)
                ownsConnection = true
            }
            defer {
                if ownsConnection { connection.cancel() }
            }

            do {
                if ownsConnection {
                    try await Self.waitUntilReady(connection)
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
                        let mediaReq = LANSyncFrameHeader(
                            kind: .requestMediaFile,
                            deviceID: deviceID,
                            deviceName: deviceName,
                            platform: .iOS,
                            projectID: pack.projectID,
                            filename: item.filename
                        )
                        try await LANSyncFramer.send(header: mediaReq, over: connection)
                        let (mediaReply, mediaPayload) = try await LANSyncFramer.receiveFrame(from: connection)
                        if mediaReply.kind == .mediaFileData, !mediaPayload.isEmpty {
                            try mediaPayload.write(to: localURL, options: [.atomic])
                            downloadedCount += 1
                        } else if item.assetType.lowercased() == "photo" {
                            let prevReq = LANSyncFrameHeader(
                                kind: .requestPreviewImage,
                                deviceID: deviceID,
                                deviceName: deviceName,
                                platform: .iOS,
                                projectID: pack.projectID,
                                filename: item.filename
                            )
                            try await LANSyncFramer.send(header: prevReq, over: connection)
                            let (prevReply, prevPayload) = try await LANSyncFramer.receiveFrame(from: connection)
                            if prevReply.kind == .previewImageData, !prevPayload.isEmpty {
                                try prevPayload.write(to: localURL, options: [.atomic])
                                downloadedCount += 1
                                isPreviewFallback = true
                            } else {
                                failedCount += 1
                                continue
                            }
                        } else {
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
                    if assetType == .photo,
                       let thumb = Self.makeThumbnailImage(from: localURL, maxPixelSize: 320) {
                        ProjectStore.saveThumbnail(thumb, projectID: project.id, entryID: entry.id)
                    }
                }
            } catch {
                errorMessage = "拉取原片中断：\(error.localizedDescription)"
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

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let req = LANSyncFrameHeader(
                kind: .requestProjectPack,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS
            )
            try await LANSyncFramer.send(header: req, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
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
                    kind: .requestPreviewImage,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: .iOS,
                    projectID: pack.projectID,
                    filename: item.filename
                )
                try await LANSyncFramer.send(header: imgReq, over: connection)
                let (imgReply, imgPayload) = try await LANSyncFramer.receiveFrame(from: connection)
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

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: peer.endpoint, using: params)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        do {
            try await Self.waitUntilReady(connection)
            let localPresets = PhotoPresetStore.loadUserPresets()
            let request = LANSyncFrameHeader(
                kind: .syncPresets,
                deviceID: deviceID,
                deviceName: deviceName,
                platform: .iOS,
                presets: localPresets.map { $0.toLANSyncPreset() }
            )
            try await LANSyncFramer.send(header: request, over: connection)
            let (reply, _) = try await LANSyncFramer.receiveFrame(from: connection)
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

    private func findMatchingProject(
        in projects: [VeyoProject],
        projectID: UUID?,
        albumSyncID: UUID?,
        projectName: String?
    ) -> VeyoProject? {
        if let albumSyncID, let match = projects.first(where: { $0.albumSyncID == albumSyncID }) {
            return match
        }
        if let projectID, let match = projects.first(where: { $0.id == projectID || $0.albumSyncID == projectID }) {
            return match
        }
        if let projectName,
           let match = projects.first(where: { $0.name.caseInsensitiveCompare(projectName) == .orderedSame }) {
            return match
        }
        return nil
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

        // Match order: albumSyncID -> id -> case-insensitive name -> filename overlap (> 0)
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
            // Unknown albumSyncID: automatically create local album and asynchronously pull all missing originals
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

    nonisolated private static func loadOriginalMediaData(projectID: UUID, filename: String) async -> Data? {
        let projects = await MainActor.run { ProjectStore.loadProjects() }
        let matchedProject = projects.first(where: { $0.id == projectID || $0.albumSyncID == projectID })
        let entry = matchedProject?.entries.first(where: {
            $0.source.filename.caseInsensitiveCompare(filename) == .orderedSame
        }) ?? projects.lazy.flatMap(\.entries).first(where: {
            $0.source.filename.caseInsensitiveCompare(filename) == .orderedSame
        })
        guard let entry else {
            return nil
        }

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

    nonisolated private static func waitUntilReady(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ResumeGate()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.tryClaim() { continuation.resume(returning: ()) }
                case .failed(let error):
                    if gate.tryClaim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if gate.tryClaim() { continuation.resume(throwing: LANSyncFramingError.connectionClosed) }
                default:
                    break
                }
            }
        }
    }
}
