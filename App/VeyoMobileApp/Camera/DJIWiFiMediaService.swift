import Darwin
import Foundation
@preconcurrency import Network
@preconcurrency import NetworkExtension
import Observation
import UIKit
import VeyoMobileCore

public enum DJICameraStorageSlot: Int, CaseIterable, Identifiable, Sendable {
    case sdCard = 1
    case internalStorage = 0

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .sdCard: "SD 卡"
        case .internalStorage: "机内 47G"
        }
    }
}

public struct DJIWiFiDiagnostics: Equatable, Sendable {
    public var localWiFiIP: String?
    public var isOnCameraSubnet: Bool = false
    public var isPersonalHotspotActive: Bool = false
    public var tcp7001Ready: Bool = false
    public var udp9004PacketsReceived: Int = 0
    public var http80Reachable: Bool = false

    public var summaryText: String {
        let ipText: String
        if let localWiFiIP {
            ipText = localWiFiIP
        } else if isPersonalHotspotActive {
            ipText = "个人热点占用"
        } else {
            ipText = "未连相机网段"
        }
        let tcp = tcp7001Ready ? "7001✓" : "7001–"
        let udp = udp9004PacketsReceived > 0 ? "9004✓(\(udp9004PacketsReceived))" : "9004–"
        let http = http80Reachable ? "HTTP✓" : "HTTP–"
        return "en0: \(ipText) · \(tcp) · \(udp) · \(http)"
    }
}

/// Manages persistent TCP `:7001` poke + UDP `:9004` DUML datalink pinned to `.wifi` (`en0`) for Osmo Action 5 Pro.
private final class DJIDUMLWiFiTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.veyo.dji.duml.wifi", qos: .userInitiated)
    private var tcpPokeConnection: NWConnection?
    private var udpConnection: NWConnection?
    private var seq: UInt16 = 1

    private func nextSeq() -> UInt16 {
        let s = seq
        seq = seq &+ 1
        if seq == 0 { seq = 1 }
        return s
    }

    func close() {
        queue.async {
            self.udpConnection?.cancel()
            self.udpConnection = nil
            self.tcpPokeConnection?.cancel()
            self.tcpPokeConnection = nil
        }
    }

    private final class QueryState: @unchecked Sendable {
        var collectedData = Data()
        var udpPackets = 0
        var finished = false
    }

    /// Runs the verified Action 5 Pro sequence:
    /// 1) TCP `:7001` poke with `SetPairingPIN("osmo")` (kept open so camera does not RST)
    /// 2) UDP `:9004` registration (`0x00/0x81`, `0x00/0x88`) + `0x00/0x26` MediaListReq
    /// 3) Collects incoming UDP datagrams and extracts any CRC-valid DUML frames & media paths.
    func queryMediaList(host: String, storage: Int) async -> (items: [DJIRemoteMediaItem], tcpReady: Bool, udpCount: Int) {
        await withCheckedContinuation { continuation in
            queue.async {
                let tcpParams = NWParameters.tcp
                tcpParams.requiredInterfaceType = .wifi

                // 1. Keep persistent TCP :7001 poke open
                if self.tcpPokeConnection == nil {
                    let tcp = NWConnection(
                        host: NWEndpoint.Host(host),
                        port: NWEndpoint.Port(rawValue: 7001)!,
                        using: tcpParams
                    )
                    self.tcpPokeConnection = tcp
                    tcp.start(queue: self.queue)
                }

                let pinFrame = DJIDUMLCodec.buildSetPairingPIN(identifier: "veyo", pin: "osmo", seq: self.nextSeq())
                self.tcpPokeConnection?.send(content: pinFrame, completion: .contentProcessed { _ in })

                // 2. Open UDP :9004 on ephemeral local port pinned to Wi-Fi
                self.udpConnection?.cancel()
                let udpParams = NWParameters.udp
                udpParams.requiredInterfaceType = .wifi
                let udp = NWConnection(
                    host: NWEndpoint.Host(host),
                    port: NWEndpoint.Port(rawValue: 9004)!,
                    using: udpParams
                )
                self.udpConnection = udp

                let state = QueryState()

                @Sendable func receiveNext() {
                    udp.receiveMessage { content, _, _, error in
                        guard !state.finished else { return }
                        if let content, !content.isEmpty {
                            state.udpPackets += 1
                            let frames = DJIDUMLCodec.scanFrames(in: content)
                            if frames.isEmpty {
                                state.collectedData.append(content)
                            } else {
                                for f in frames {
                                    state.collectedData.append(f.payload)
                                }
                            }
                        }
                        if error == nil && !state.finished {
                            receiveNext()
                        }
                    }
                }

                udp.start(queue: self.queue)
                receiveNext()

                // Wait 400ms after TCP :7001 poke before sending UDP registration + 0x00/0x26 MediaListReq
                self.queue.asyncAfter(deadline: .now() + 0.4) {
                    guard !state.finished else { return }
                    let regInfo = DJIDUMLCodec.buildDeviceInfoRegister(seq: self.nextSeq())
                    let regApp = DJIDUMLCodec.buildAppRegister(seq: self.nextSeq())
                    let listReq = DJIDUMLCodec.buildMediaListRequest(startIndex: 1, count: 60, seq: self.nextSeq())

                    udp.send(content: regInfo, completion: .contentProcessed { _ in })
                    udp.send(content: regApp, completion: .contentProcessed { _ in })
                    udp.send(content: listReq, completion: .contentProcessed { _ in })
                }

                // Second burst at 1.2s in case camera needed warm-up
                self.queue.asyncAfter(deadline: .now() + 1.2) {
                    guard !state.finished else { return }
                    let regApp = DJIDUMLCodec.buildAppRegister(seq: self.nextSeq())
                    let listReq = DJIDUMLCodec.buildMediaListRequest(startIndex: 1, count: 60, seq: self.nextSeq())
                    udp.send(content: regApp, completion: .contentProcessed { _ in })
                    udp.send(content: listReq, completion: .contentProcessed { _ in })
                }

                // Finish collection at 2.8s
                self.queue.asyncAfter(deadline: .now() + 2.8) {
                    guard !state.finished else { return }
                    state.finished = true
                    let tcpReady = (self.tcpPokeConnection?.state == .ready)
                    let items = DJIDUMLCodec.extractMediaItems(fromPayload: state.collectedData, host: host, storage: storage)
                    continuation.resume(returning: (items, tcpReady, state.udpPackets))
                }
            }
        }
    }
}

/// Wi-Fi 6 local hotspot join, TCP 7001 / UDP 9004 DUML media discovery, and `/v2` HTTP offload for DJI Osmo Action 5 Pro (`192.168.2.1`).
@Observable
@MainActor
public final class DJIWiFiMediaService {
    public var ssid: String {
        didSet { UserDefaults.standard.set(ssid, forKey: Self.ssidKey) }
    }
    public var password: String {
        didSet { UserDefaults.standard.set(password, forKey: Self.passwordKey) }
    }
    public var cameraHost: String = "192.168.2.1"
    public var storageSlot: DJICameraStorageSlot = .sdCard

    public var isJoiningWiFi: Bool = false
    public var isConnectedToCameraWiFi: Bool = false
    public var needsManualWiFiSettingsFallback: Bool = false
    public var isLoadingMediaList: Bool = false
    public var statusMessage: String = "点击下方连接相机 Wi-Fi 6 热点，免 Mimo 无线浏览并导入素材"
    public var diagnostics: DJIWiFiDiagnostics = DJIWiFiDiagnostics()
    public var remoteItems: [DJIRemoteMediaItem] = []
    public var thumbnailCache: [String: UIImage] = [:]

    public var isDownloading: Bool = false
    public var downloadCurrentIndex: Int = 0
    public var downloadTotalCount: Int = 0
    public var downloadCurrentFilename: String = ""
    public var downloadProgressFraction: Double = 0

    private var downloadTask: Task<Void, Never>?
    private let urlSession: URLSession
    private let dumlTransport = DJIDUMLWiFiTransport()
    private var inFlightThumbnailIDs: Set<String> = []

    private static let ssidKey = "veyo.dji.wifi.ssid"
    private static let passwordKey = "veyo.dji.wifi.password"

    public init() {
        self.ssid = UserDefaults.standard.string(forKey: Self.ssidKey) ?? "OsmoAction5Pro-"
        self.password = UserDefaults.standard.string(forKey: Self.passwordKey) ?? "12345678"
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        config.allowsCellularAccess = false // Force Wi-Fi so 192.168.2.1 never routes over 4G/5G
        self.urlSession = URLSession(configuration: config)
    }

    /// Inspects `en0` (Wi-Fi) and `bridge100` (Personal Hotspot) IPv4 addresses via `getifaddrs`
    /// to confirm whether iPhone has joined the camera SoftAP (`192.168.2.x`) or is blocked by Personal Hotspot.
    public func refreshLocalWiFiInterfaceStatus() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            diagnostics.localWiFiIP = nil
            diagnostics.isOnCameraSubnet = false
            diagnostics.isPersonalHotspotActive = false
            return nil
        }
        defer { freeifaddrs(ifaddr) }

        var en0IP: String?
        var hotspotActive = false
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    let nulIdx = hostname.firstIndex(of: 0) ?? hostname.endIndex
                    let ip = String(decoding: hostname[..<nulIdx].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.isEmpty && !ip.hasPrefix("169.254.") {
                        en0IP = ip
                    }
                } else if name == "bridge100" {
                    let flags = Int32(interface.ifa_flags)
                    if (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 {
                        hotspotActive = true
                    }
                }
            }
            ptr = interface.ifa_next
        }

        diagnostics.localWiFiIP = en0IP
        diagnostics.isOnCameraSubnet = (en0IP?.hasPrefix("192.168.2.") == true)
        diagnostics.isPersonalHotspotActive = hotspotActive
        return en0IP
    }

    /// Automatically called when returning to foreground (e.g. after joining camera Wi-Fi in iOS Settings).
    public func handleAppBecameActive() async {
        _ = refreshLocalWiFiInterfaceStatus()
        guard needsManualWiFiSettingsFallback || isConnectedToCameraWiFi || diagnostics.isOnCameraSubnet else { return }
        let reachable: Bool
        if diagnostics.isOnCameraSubnet {
            reachable = true
        } else {
            reachable = await probeCameraHTTPReachable()
        }
        if reachable {
            needsManualWiFiSettingsFallback = false
            isConnectedToCameraWiFi = true
            await refreshRemoteMediaList()
        }
    }

    public func openSystemWiFiSettings() {
        let trimmedPass = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPass.isEmpty {
            UIPasteboard.general.string = trimmedPass
        }
        needsManualWiFiSettingsFallback = true
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// Joins the DJI Osmo Action 5 Pro Wi-Fi 6 AP (optionally waking AP over BLE first),
    /// waits for `en0` DHCP lease `192.168.2.x`, and queries media via TCP 7001 + UDP 9004 + HTTP `/v2`.
    public func joinCameraWiFi(ble: DJIBluetoothService? = nil) async {
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPass = password.trimmingCharacters(in: .whitespacesAndNewlines)

        isJoiningWiFi = true
        defer { isJoiningWiFi = false }

        // 1. Already on 192.168.2.x SoftAP? Go straight to media query.
        _ = refreshLocalWiFiInterfaceStatus()
        if diagnostics.isOnCameraSubnet {
            needsManualWiFiSettingsFallback = false
            isConnectedToCameraWiFi = true
            statusMessage = "已连入相机热点（\(diagnostics.localWiFiIP ?? cameraHost)），正在读取机内相册…"
            await refreshRemoteMediaList()
            return
        }

        if diagnostics.isPersonalHotspotActive && diagnostics.localWiFiIP == nil {
            needsManualWiFiSettingsFallback = true
            statusMessage = "检测到 iPhone 正在开启「个人热点」（灵动岛绿色双环），iOS 无法同时加入相机 Wi-Fi。请先关闭个人热点再点连接。"
            return
        }

        guard !trimmedSSID.isEmpty else {
            statusMessage = "请先填写相机 Wi-Fi 名称（相机下滑 → 设置 → 无线连接 → 无线信息）"
            return
        }
        guard trimmedPass.count >= 8 else {
            statusMessage = "请先填写 8 位以上 Wi-Fi 密码（Action 5 Pro 默认密码通常为 12345678）"
            return
        }

        // 2. If BLE is paired, wake the Action 5 Pro 5.8 GHz SoftAP first via DUML 0x07/0x45 + 0x07/0x47
        if let ble, ble.isPaired {
            statusMessage = "正在通过蓝牙唤醒相机 Wi-Fi 6 热点…"
            ble.wakeCameraWiFiAP(ssid: trimmedSSID, password: trimmedPass)
            try? await Task.sleep(for: .milliseconds(1200))
        }

        // 3. Clear any stale cached NEHotspotConfiguration profile so iOS re-triggers real Wi-Fi association
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: trimmedSSID)
        try? await Task.sleep(for: .milliseconds(180))

        statusMessage = "正在加入 \(trimmedSSID)…"
        let config = NEHotspotConfiguration(ssid: trimmedSSID, passphrase: trimmedPass, isWEP: false)
        config.joinOnce = true

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NEHotspotConfigurationManager.shared.apply(config) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
            await waitForCameraSubnetDHCPAndRefresh(ssid: trimmedSSID)
        } catch let nsError as NSError {
            if nsError.domain == NEHotspotConfigurationErrorDomain {
                let code = NEHotspotConfigurationError(rawValue: nsError.code)
                switch code {
                case .alreadyAssociated:
                    await waitForCameraSubnetDHCPAndRefresh(ssid: trimmedSSID)
                    return
                case .userDenied:
                    statusMessage = "已取消自动加入 Wi-Fi，可重试或点击下方去系统设置手动连入。"
                    needsManualWiFiSettingsFallback = true
                    return
                case .invalidWPAPassphrase:
                    statusMessage = "Wi-Fi 密码格式无效（需 8 位以上，请核对相机「无线信息」中的密码）。"
                    return
                case .internal:
                    UIPasteboard.general.string = trimmedPass
                    needsManualWiFiSettingsFallback = true
                    statusMessage = "系统加网返回 internal error（已复制密码）。请点下方「去系统设置」手动连入 \(trimmedSSID)。"
                    return
                default:
                    break
                }
            }
            UIPasteboard.general.string = trimmedPass
            needsManualWiFiSettingsFallback = true
            statusMessage = "加入 \(trimmedSSID) 失败（code \(nsError.code)：\(nsError.localizedDescription)）。请确认关闭个人热点、相机 Wi-Fi 已开且密码正确，或点「去系统设置」手动连入（已复制密码）。"
        }
    }

    private func waitForCameraSubnetDHCPAndRefresh(ssid: String) async {
        statusMessage = "已关联 \(ssid)，等待分配 192.168.2.x 地址…"
        for _ in 0..<14 {
            _ = refreshLocalWiFiInterfaceStatus()
            if diagnostics.isOnCameraSubnet {
                break
            }
            try? await Task.sleep(for: .milliseconds(350))
        }
        needsManualWiFiSettingsFallback = false
        isConnectedToCameraWiFi = diagnostics.isOnCameraSubnet
        if diagnostics.isOnCameraSubnet {
            statusMessage = "已连入 \(ssid)（\(diagnostics.localWiFiIP ?? "")），正在通过 DUML 9004 读取相册…"
            await refreshRemoteMediaList()
        } else if diagnostics.isPersonalHotspotActive {
            statusMessage = "检测到 iPhone 正在开「个人热点」，Wi-Fi 被热点占用无法连入相机。请先关闭个人热点，再点「唤醒并连 Wi-Fi 6」。"
            needsManualWiFiSettingsFallback = true
        } else {
            statusMessage = "iPhone 当前仍走蜂窝/原网络（en0: \(diagnostics.localWiFiIP ?? "无")），未拿到相机 192.168.2.x 地址。请在相机屏幕确认无线热点已开，或去系统 Wi-Fi 手动选中 \(ssid)。"
            needsManualWiFiSettingsFallback = true
        }
    }

    private func probeCameraHTTPReachable() async -> Bool {
        let probeURLs = [
            "http://\(cameraHost)/v2?storage=\(storageSlot.rawValue)&path=DCIM/",
            "http://\(cameraHost)/"
        ]
        for raw in probeURLs {
            guard let url = URL(string: raw) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 2.0
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            do {
                let (_, response) = try await urlSession.data(for: req)
                if response is HTTPURLResponse {
                    diagnostics.http80Reachable = true
                    return true
                }
            } catch {
                continue
            }
        }
        diagnostics.http80Reachable = false
        return false
    }

    /// Queries the Action 5 Pro media list via TCP `:7001` poke + UDP `:9004` DUML (`0x00/0x26` -> `0x00/0x27`),
    /// with fallback HTTP `/api/v1/media/list` & `/DCIM/` check.
    public func refreshRemoteMediaList() async {
        isLoadingMediaList = true
        defer { isLoadingMediaList = false }

        _ = refreshLocalWiFiInterfaceStatus()
        guard diagnostics.isOnCameraSubnet else {
            diagnostics.tcp7001Ready = false
            diagnostics.udp9004PacketsReceived = 0
            diagnostics.http80Reachable = false
            statusMessage = "iPhone 尚未连上相机热点（当前 \(diagnostics.localWiFiIP ?? "4G/未连 Wi-Fi")）。请先在系统 Wi-Fi 连入 \(ssid) 后再刷新。"
            return
        }

        let httpOK = await probeCameraHTTPReachable()
        let dumlResult = await dumlTransport.queryMediaList(host: cameraHost, storage: storageSlot.rawValue)
        diagnostics.tcp7001Ready = dumlResult.tcpReady
        diagnostics.udp9004PacketsReceived = dumlResult.udpCount

        if !dumlResult.items.isEmpty {
            isConnectedToCameraWiFi = true
            needsManualWiFiSettingsFallback = false
            remoteItems = dumlResult.items.sorted { $0.captureDate > $1.captureDate }
            statusMessage = "已从 \(storageSlot.displayName) 读取 \(remoteItems.count) 个素材"
            return
        }

        // Secondary HTTP directory fallback (in case firmware exposes JSON or HTML directory)
        let candidateEndpoints = [
            "http://\(cameraHost)/api/v1/media/list",
            "http://\(cameraHost):8080/api/v1/media/list",
            "http://\(cameraHost)/DCIM/100MEDIA/"
        ]
        for endpoint in candidateEndpoints {
            guard let url = URL(string: endpoint) else { continue }
            do {
                let (data, response) = try await urlSession.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continue
                }
                let parsed = parseMediaListPayload(data, baseHost: cameraHost)
                if !parsed.isEmpty {
                    isConnectedToCameraWiFi = true
                    needsManualWiFiSettingsFallback = false
                    remoteItems = parsed.sorted { $0.captureDate > $1.captureDate }
                    statusMessage = "已从相机读取 \(remoteItems.count) 个素材"
                    return
                }
            } catch {
                continue
            }
        }

        if httpOK || dumlResult.tcpReady || dumlResult.udpCount > 0 {
            isConnectedToCameraWiFi = true
            statusMessage = "已连入相机热点（\(diagnostics.summaryText)），当前存储槽位未返回列表。可切换「SD 卡 / 机内 47G」或先切到「本地」标签浏览导入。"
        } else {
            statusMessage = "已连上 192.168.2.x 但未收到相机媒体响应（\(diagnostics.summaryText)）。请确认相机处于开机且未在录制状态。"
        }
    }

    public func loadThumbnailIfNeeded(for item: DJIRemoteMediaItem) {
        guard thumbnailCache[item.id] == nil,
              !inFlightThumbnailIDs.contains(item.id),
              let urlStr = item.thumbnailURLString,
              let url = URL(string: urlStr) else {
            return
        }
        inFlightThumbnailIDs.insert(item.id)
        let itemID = item.id
        let isPhoto = (item.mediaType == .photo)

        Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightThumbnailIDs.remove(itemID) }
            var req = URLRequest(url: url)
            req.timeoutInterval = 6
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            if isPhoto {
                req.setValue("bytes=0-131071", forHTTPHeaderField: "Range")
            }
            do {
                let (data, response) = try await self.urlSession.data(for: req)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
                if let img = UIImage(data: data) {
                    self.thumbnailCache[itemID] = img
                }
            } catch {
                return
            }
        }
    }

    public func cancelDownloads() {
        downloadTask?.cancel()
    }

    public func disconnectTransport() {
        dumlTransport.close()
        isConnectedToCameraWiFi = false
    }

    /// Downloads selected remote items via Action 5 Pro `lighttpd` (`/v2?storage=...&path=...`) into local Veyo import folder.
    public func downloadItems(
        _ items: [DJIRemoteMediaItem],
        deleteFromCameraAfterDownload: Bool,
        onComplete: @escaping @MainActor ([URL], [String: [Double]], Int) -> Void
    ) {
        guard !isDownloading, !items.isEmpty else { return }
        isDownloading = true
        downloadCurrentIndex = 0
        downloadTotalCount = items.count
        downloadCurrentFilename = items.first?.filename ?? ""
        downloadProgressFraction = 0

        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let destDir = docs
                .appendingPathComponent("VeyoDJIImports", isDirectory: true)
                .appendingPathComponent("Action5Pro_\(stamp)", isDirectory: true)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

            var downloadedURLs: [URL] = []
            var highlightsByFilename: [String: [Double]] = [:]
            var failedCount = 0

            for (idx, item) in items.enumerated() {
                if Task.isCancelled { break }
                self.downloadCurrentIndex = idx + 1
                self.downloadCurrentFilename = item.filename
                self.downloadProgressFraction = Double(idx) / Double(items.count)

                guard let remoteURL = URL(string: item.downloadURLString) else {
                    failedCount += 1
                    continue
                }
                var req = URLRequest(url: remoteURL)
                req.setValue("*/*", forHTTPHeaderField: "Accept")
                req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
                do {
                    let (tempURL, response) = try await self.urlSession.download(for: req)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        failedCount += 1
                        continue
                    }
                    let targetURL = destDir.appendingPathComponent(item.filename)
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        try? FileManager.default.removeItem(at: targetURL)
                    }
                    try FileManager.default.moveItem(at: tempURL, to: targetURL)
                    downloadedURLs.append(targetURL)
                    if !item.highlightTimestamps.isEmpty {
                        highlightsByFilename[item.filename] = item.highlightTimestamps
                    }
                    if deleteFromCameraAfterDownload {
                        await self.tryDeleteRemoteItem(item)
                    }
                } catch {
                    failedCount += 1
                }
            }

            self.isDownloading = false
            self.downloadCurrentIndex = 0
            self.downloadTotalCount = 0
            self.downloadCurrentFilename = ""
            self.downloadProgressFraction = 0
            self.downloadTask = nil

            onComplete(downloadedURLs, highlightsByFilename, failedCount)
        }
    }

    private func tryDeleteRemoteItem(_ item: DJIRemoteMediaItem) async {
        guard let url = URL(string: item.downloadURLString) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        _ = try? await urlSession.data(for: req)
    }

    private func parseMediaListPayload(_ data: Data, baseHost: String) -> [DJIRemoteMediaItem] {
        if let decoded = try? JSONDecoder().decode([DJIRemoteMediaItem].self, from: data) {
            return decoded
        }
        return DJIDUMLCodec.extractMediaItems(fromPayload: data, host: baseHost, storage: storageSlot.rawValue)
    }
}
