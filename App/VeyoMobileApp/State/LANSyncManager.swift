import Foundation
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
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    let deviceID: String
    let deviceName: String

    var onProjectsDidUpdate: (() -> Void)?

    private let networkQueue = DispatchQueue(label: "com.veyo.mobile.lansync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?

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
                            let msg = self.applyIncomingPackFromMac(pack)
                            let ack = LANSyncFrameHeader(
                                kind: .ack,
                                deviceID: self.deviceID,
                                deviceName: self.deviceName,
                                platform: .iOS,
                                message: msg
                            )
                            try await LANSyncFramer.send(header: ack, over: connection)
                        }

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
                statusMessage = reply.message ?? "已推送到 \(peer.name)，请在 Mac 上确认同步"
            } else {
                errorMessage = reply.message ?? "推送未完成"
            }
        } catch {
            errorMessage = "推送失败：\(error.localizedDescription)"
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

    private func applyIncomingPackFromMac(_ pack: VeyoHandoffPack) -> String {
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

        let summary = VeyoHandoffPack.apply(pack, to: &projects[idx])
        if summary.totalUpdated > 0 {
            ProjectStore.saveProject(projects[idx])
            onProjectsDidUpdate?()
            statusMessage = "已同步 Mac「\(pack.projectName)」：更新 \(summary.updatedPhotos) 照片、\(summary.updatedVideos) 视频"
            return "手机端已同步：更新 \(summary.updatedPhotos) 张照片、\(summary.updatedVideos) 段视频"
        } else {
            return "未在手机项目「\(projects[idx].name)」中找到匹配的文件名"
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
