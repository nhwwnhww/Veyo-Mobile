import Foundation
import NetworkExtension
import Observation
import VeyoMobileCore

/// Wi-Fi 6 local hotspot join & wireless media offload service for DJI Osmo Action 5 Pro (`192.168.2.1`).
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

    public var isJoiningWiFi: Bool = false
    public var isConnectedToCameraWiFi: Bool = false
    public var isLoadingMediaList: Bool = false
    public var statusMessage: String = "连接相机 Wi-Fi 6 热点后即可免 Mimo 无线浏览与高速导片"
    public var remoteItems: [DJIRemoteMediaItem] = []

    public var isDownloading: Bool = false
    public var downloadCurrentIndex: Int = 0
    public var downloadTotalCount: Int = 0
    public var downloadCurrentFilename: String = ""
    public var downloadProgressFraction: Double = 0

    private var downloadTask: Task<Void, Never>?
    private let urlSession: URLSession

    private static let ssidKey = "veyo.dji.wifi.ssid"
    private static let passwordKey = "veyo.dji.wifi.password"

    public init() {
        self.ssid = UserDefaults.standard.string(forKey: Self.ssidKey) ?? "OsmoAction5Pro-"
        self.password = UserDefaults.standard.string(forKey: Self.passwordKey) ?? "12345678"
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: config)
    }

    /// Joins the DJI Osmo Action 5 Pro Wi-Fi 6 AP via `NEHotspotConfigurationManager`.
    public func joinCameraWiFi() async {
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSSID.isEmpty else {
            statusMessage = "请先填写相机 Wi-Fi 名称（相机设置 → 无线连接 → 无线信息）"
            return
        }
        isJoiningWiFi = true
        statusMessage = "正在加入 \(trimmedSSID)…"
        defer { isJoiningWiFi = false }

        let config = NEHotspotConfiguration(ssid: trimmedSSID, passphrase: password, isWEP: false)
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
            isConnectedToCameraWiFi = true
            statusMessage = "已加入 \(trimmedSSID)，正在读取机内素材列表…"
            await refreshRemoteMediaList()
        } catch {
            statusMessage = "加入 Wi-Fi 失败（可在系统「设置 → 无线局域网」手动连入后再点刷新）：\(error.localizedDescription)"
        }
    }

    /// Fetches the media list from the camera's local HTTP / DUML media service at `192.168.2.1`.
    public func refreshRemoteMediaList() async {
        isLoadingMediaList = true
        defer { isLoadingMediaList = false }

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
                isConnectedToCameraWiFi = true
                remoteItems = parsed
                statusMessage = parsed.isEmpty
                    ? "已连接 \(cameraHost)，当前目录未发现素材"
                    : "已从相机读取 \(parsed.count) 个素材"
                return
            } catch {
                continue
            }
        }

        statusMessage = "未检测到 \(cameraHost) 的媒体服务：请确认 iPhone 已连上 Action 5 Pro 热点并开启相机无线连接。"
    }

    public func cancelDownloads() {
        downloadTask?.cancel()
    }

    /// Downloads selected remote items into a local Veyo import folder and returns downloaded URLs + highlight maps.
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
                do {
                    let (tempURL, response) = try await self.urlSession.download(from: remoteURL)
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
        // 1. JSON array format
        if let decoded = try? JSONDecoder().decode([DJIRemoteMediaItem].self, from: data) {
            return decoded
        }
        // 2. HTML directory listing fallback (`href="DJI_2026....MP4"`)
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        let pattern = #"href="([^"]+\.(?:MP4|MOV|JPG|JPEG|DNG))""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, range: range)
        return matches.enumerated().compactMap { idx, match -> DJIRemoteMediaItem? in
            guard let r = Range(match.range(at: 1), in: html) else { return nil }
            let rawName = String(html[r])
            let filename = URL(fileURLWithPath: rawName).lastPathComponent
            let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
            let type: DJIRemoteMediaType = (ext == "dng") ? .dngRaw : ((ext == "jpg" || ext == "jpeg") ? .photo : .video)
            let downloadURL = rawName.hasPrefix("http")
                ? rawName
                : "http://\(baseHost)/DCIM/100MEDIA/\(filename)"
            return DJIRemoteMediaItem(
                fileIndex: UInt32(idx + 1),
                filename: filename,
                mediaType: type,
                fileSizeBytes: 0,
                colorProfileHint: type == .video ? .djiDLogMProbable : .none,
                downloadURLString: downloadURL
            )
        }
    }
}
