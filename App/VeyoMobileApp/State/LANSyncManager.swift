import Foundation
import ImageIO
import Network
import Photos
import UIKit
import VeyoMobileCore

struct MobileLANSyncPeer: Identifiable, Equatable {
    let id: String
    var name: String
    var platform: LANSyncPlatform
    var endpoint: NWEndpoint
    var projects: [LANSyncProjectSummary]
    var lastSeen: Date

    static func == (lhs: MobileLANSyncPeer, rhs: MobileLANSyncPeer) -> Bool {
        lhs.id == rhs.id &&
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

    let deviceID: String
    let deviceName: String

    var onProjectsDidUpdate: (() -> Void)?
    var onPresetsDidUpdate: (() -> Void)?

    private let networkQueue = DispatchQueue(label: "com.veyo.mobile.lansync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var autoPushTask: Task<Void, Never>?
    private var suppressAutoPushUntil: Date = .distantPast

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
                var activeNames: Set<String> = []
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    if name == self.deviceName { continue }
                    activeNames.insert(name)
                    if !self.discoveredPeers.contains(where: { $0.name == name }) {
                        Task { await self.probePeer(endpoint: result.endpoint, fallbackName: name) }
                    }
                }
                self.discoveredPeers.removeAll { !activeNames.contains($0.name) }
            }
        }
        newBrowser.start(queue: networkQueue)
        self.browser = newBrowser
    }

    // MARK: - Incoming Server Loop

    private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        Task { [weak self] in
            defer { connection.cancel() }
            guard let self else { return }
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
                        let target = all.first(where: { $0.id == header.projectID }) ?? all.first
                        if let project = target {
                            let pack = VeyoHandoffPack.build(from: project)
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
                            self.markProjectSyncedToMac(id: project.id, macName: header.deviceName)
                        } else {
                            let err = LANSyncFrameHeader(
                                kind: .error,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                message: "手机端暂无可同步项目"
                            )
                            try await LANSyncFramer.send(header: err, over: connection)
                        }

                    case .requestMediaFile:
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

                    case .projectPack:
                        if let pack = header.handoffPack {
                            let msg = self.applyIncomingPackFromMac(pack, macName: header.deviceName)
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
                        let msg = "预设已合并：共 \(result.merged.count) 个（新增 \(result.addedCount)、更新 \(result.updatedCount)）"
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
                        return
                    }
                }
            } catch {
                // Connection closed normally
            }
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
        } catch {
            // Peer probe ignored
        }
    }

    func pushProject(_ project: VeyoProject, to peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "正在推送「\(project.name)」到 \(peer.name)…"
        defer { isSyncing = false }

        let pack = VeyoHandoffPack.build(from: project)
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
                markProjectSyncedToMac(id: project.id, macName: peer.name)
                statusMessage = reply.message ?? "已推送到 \(peer.name)，请在 Mac 上确认同步"
            } else {
                errorMessage = reply.message ?? "推送未完成"
            }
        } catch {
            errorMessage = "推送失败：\(error.localizedDescription)"
        }
    }

    func bidirectionalSyncProject(_ project: VeyoProject, with peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "1/2 正在从 \(peer.name) 拉取最新改动…"
        defer { isSyncing = false }

        var latestProject = ProjectStore.loadProjects().first(where: { $0.id == project.id }) ?? project
        var phoneUpdatedCount = 0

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

            if reply.kind == .projectPack, let macPack = reply.handoffPack {
                let localNames = Set(latestProject.entries.map { $0.source.filename.lowercased() })
                let hasOverlap = macPack.items.contains { localNames.contains($0.filename.lowercased()) }
                if macPack.projectID == latestProject.id
                    || macPack.projectName.caseInsensitiveCompare(latestProject.name) == .orderedSame
                    || hasOverlap {
                    let summary = VeyoHandoffPack.apply(macPack, to: &latestProject, newestWins: true)
                    phoneUpdatedCount = summary.totalUpdated
                    if phoneUpdatedCount > 0 {
                        ProjectStore.saveProject(latestProject)
                        onProjectsDidUpdate?()
                    }
                }
            }
        } catch {
            // If Mac has no project open yet, continue to push so Mac can clone it
        }

        statusMessage = "2/2 正在将合并后的最新状态推送到 \(peer.name)…"
        let mergedPack = VeyoHandoffPack.build(from: latestProject)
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
                markProjectSyncedToMac(id: latestProject.id, macName: peer.name)
                if phoneUpdatedCount > 0 {
                    statusMessage = "双向同步完成：手机更新 \(phoneUpdatedCount) 项，已同步到 \(peer.name)"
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

    /// Silently pushes local mobile edits (e.g. offline star ratings or grades) to an online Mac
    /// when both apps are open on the same LAN and share the same project.
    func scheduleSilentAutoPush(project: VeyoProject) {
        guard Date() >= suppressAutoPushUntil, !isSyncing else { return }
        let matchedPeer = discoveredPeers.first { peer in
            guard peer.platform == .macOS else { return false }
            return peer.projects.contains {
                $0.id == project.id || $0.name.caseInsensitiveCompare(project.name) == .orderedSame
            }
        }
        guard let peer = matchedPeer else { return }

        autoPushTask?.cancel()
        autoPushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(900))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isSyncing, Date() >= self.suppressAutoPushUntil else { return }
            let latestProject = ProjectStore.loadProjects().first(where: { $0.id == project.id }) ?? project
            let pack = VeyoHandoffPack.build(from: latestProject)

            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let connection = NWConnection(to: peer.endpoint, using: params)
            connection.start(queue: self.networkQueue)
            defer { connection.cancel() }

            do {
                try await Self.waitUntilReady(connection)
                let frame = LANSyncFrameHeader(
                    kind: .projectPack,
                    deviceID: self.deviceID,
                    deviceName: self.deviceName,
                    platform: .iOS,
                    projectID: latestProject.id,
                    projectName: latestProject.name,
                    handoffPack: pack
                )
                try await LANSyncFramer.send(header: frame, over: connection)
                if let (reply, _) = try? await LANSyncFramer.receiveFrame(from: connection), reply.kind == .ack {
                    self.markProjectSyncedToMac(id: latestProject.id, macName: peer.name)
                }
            } catch {
                // Silent failure when peer closes or leaves LAN
            }
        }
    }

    func pullCurrentProjectFromMac(_ peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "正在从 \(peer.name) 拉取编辑参数…"
        defer { isSyncing = false }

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
            if reply.kind == .projectPack, let pack = reply.handoffPack {
                statusMessage = applyIncomingPackFromMac(pack)
            } else {
                errorMessage = reply.message ?? "未能从 Mac 获取项目数据"
            }
        } catch {
            errorMessage = "拉取失败：\(error.localizedDescription)"
        }
    }

    func pullProjectWithPreviewsFromMac(_ peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        syncProgress = 0
        statusMessage = "正在从 \(peer.name) 获取项目索引…"
        defer {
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
                errorMessage = reply.message ?? "未能从 Mac 获取项目索引"
                return
            }

            let photoItems = pack.items.filter { $0.assetType.lowercased() == "photo" }
            guard !photoItems.isEmpty else {
                statusMessage = "Mac 项目「\(pack.projectName)」暂无可拉取的照片预览图"
                return
            }

            let previewDir = Self.previewCacheDirectory(for: pack.projectID)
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
            let existingIndex = projects.firstIndex(where: { $0.id == pack.projectID })
                ?? projects.firstIndex(where: {
                    $0.name.caseInsensitiveCompare(pack.projectName) == .orderedSame
                })

            var project: VeyoProject
            if let existingIndex {
                project = projects[existingIndex]
            } else {
                let name = VeyoProject.validatedName(pack.projectName) ?? "Mac 同步项目"
                project = VeyoProject(
                    id: pack.projectID,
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
                    project.entries[entryIdx].rating = clampedRating
                    let baseGrade = project.entries[entryIdx].photoGrade ?? PhotoGradeSettings()
                    project.entries[entryIdx].photoGrade = item.photoGrade?.toPhotoGradeSettings(base: baseGrade) ?? baseGrade
                    project.entries[entryIdx].cachedSpecBadge = "2048px 预览"
                    entryID = project.entries[entryIdx].id
                } else {
                    let entry = ProjectMediaEntry(
                        assetType: .photo,
                        source: source,
                        rating: clampedRating,
                        grade: .default,
                        photoGrade: item.photoGrade?.toPhotoGradeSettings() ?? PhotoGradeSettings(),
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

            if project.coverEntryID == nil {
                project.coverEntryID = project.entries.first?.id
            }
            project.updatedAt = Date()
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
            errorMessage = "拉取项目与预览图失败：\(error.localizedDescription)"
        }
    }

    func syncPresetsWithPeer(_ peer: MobileLANSyncPeer) async {
        isSyncing = true
        errorMessage = nil
        statusMessage = "正在与 \(peer.name) 同步自定义预设…"
        defer { isSyncing = false }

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
                statusMessage = "预设同步完成：共 \(result.merged.count) 个（新增 \(result.addedCount)、更新 \(result.updatedCount)）"
            } else if reply.kind == .ack {
                statusMessage = reply.message ?? "已完成预设同步"
            } else {
                errorMessage = reply.message ?? "未能完成预设同步"
            }
        } catch {
            errorMessage = "预设同步失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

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
                name: project.name,
                photoCount: photoCount,
                videoCount: videoCount,
                ratedCount: ratedCount,
                editedCount: editedCount,
                updatedAt: project.updatedAt
            )
        }
    }

    private func markProjectSyncedToMac(id: UUID, macName: String?) {
        var projects = ProjectStore.loadProjects()
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        let cleanName = macName?.trimmingCharacters(in: .whitespacesAndNewlines)
        projects[idx].lastSyncedToMacAt = Date()
        if let cleanName, !cleanName.isEmpty {
            projects[idx].lastSyncedMacName = cleanName
        }
        ProjectStore.saveProject(projects[idx])
        onProjectsDidUpdate?()
    }

    private func applyIncomingPackFromMac(_ pack: VeyoHandoffPack, macName: String? = nil) -> String {
        var projects = ProjectStore.loadProjects()
        let packNames = Set(pack.items.map { $0.filename.lowercased() })

        // Find best matching local project: exact ID -> exact name -> highest filename overlap
        let bestIndex: Int? = projects.firstIndex(where: { $0.id == pack.projectID })
            ?? projects.firstIndex(where: { $0.name.caseInsensitiveCompare(pack.projectName) == .orderedSame })
            ?? projects.indices.max(by: { lhs, rhs in
                let lc = projects[lhs].entries.filter { packNames.contains($0.source.filename.lowercased()) }.count
                let rc = projects[rhs].entries.filter { packNames.contains($0.source.filename.lowercased()) }.count
                return lc < rc
            })

        guard let idx = bestIndex else {
            return "手机端暂无匹配的项目可接收「\(pack.projectName)」"
        }

        let summary = VeyoHandoffPack.apply(pack, to: &projects[idx], newestWins: true)
        let wasMarkedSynced = projects[idx].lastSyncedToMacAt != nil
        projects[idx].lastSyncedToMacAt = Date()
        if let macName, !macName.isEmpty {
            projects[idx].lastSyncedMacName = macName
        }
        if summary.totalUpdated > 0 {
            suppressAutoPushUntil = Date().addingTimeInterval(2.0)
            ProjectStore.saveProject(projects[idx])
            onProjectsDidUpdate?()
            statusMessage = "已同步 Mac「\(pack.projectName)」：更新 \(summary.updatedPhotos) 照片、\(summary.updatedVideos) 视频"
            return "手机更新 \(summary.updatedPhotos) 张照片、\(summary.updatedVideos) 段视频"
        } else {
            if !wasMarkedSynced {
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
        guard let project = projects.first(where: { $0.id == projectID }),
              let entry = project.entries.first(where: {
                  $0.source.filename.caseInsensitiveCompare(filename) == .orderedSame
              }) else {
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
