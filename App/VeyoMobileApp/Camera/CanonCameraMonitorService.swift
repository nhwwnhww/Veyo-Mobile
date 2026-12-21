import CoreGraphics
import Foundation
import Network
import UIKit
import VeyoMobileCore

public enum CanonMonitorServiceError: LocalizedError, Sendable {
    case invalidEndpoint
    case httpError(Int, String)
    case decodingFailed(String)
    case liveViewUnavailable
    case ptpipFailed(String)
    case uvcUnavailableOnIPhone

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            "无效的相机 IP 或端口地址。"
        case .httpError(let code, let detail):
            "相机返回错误 (\(code))：\(detail)"
        case .decodingFailed(let detail):
            "解析相机响应失败：\(detail)"
        case .liveViewUnavailable:
            "未能从相机获取实时取景画面，请确认机身处于拍摄待机状态。"
        case .ptpipFailed(let detail):
            "PTP/IP 连接失败：\(detail)"
        case .uvcUnavailableOnIPhone:
            "iPhone 当前系统版本暂未对第三方 App 开放 USB-C UVC 外接摄像头权限（路线 C 将在 iPad/Mac 或系统开放后自动启用）。请先使用路线 A（Wi-Fi CCAPI / PTP-IP）。"
        }
    }
}

// MARK: - Canon CCAPI (HTTP REST over Wi-Fi)

/// Official Canon Camera Control API (CCAPI) HTTP/JSON client.
/// Works with EOS R6 Mark II (Firmware 1.7.0+ with CCAPI activated) and any CCAPI-enabled EOS R body.
public actor CanonCCAPIClient {
    private let session: URLSession
    private var apiVersionPrefix: String = "ver100"
    private var contentsVersionPrefix: String = "ver110"

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6.0
        config.timeoutIntervalForResource = 30.0
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    private func makeURL(host: String, port: Int, path: String, queryItems: [URLQueryItem]? = nil) throws -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        components.port = port
        components.path = path.hasPrefix("/") ? path : "/\(path)"
        components.queryItems = queryItems
        guard let url = components.url else {
            throw CanonMonitorServiceError.invalidEndpoint
        }
        return url
    }

    public func probeDevice(host: String, port: Int) async throws -> CameraDeviceInfo {
        let rootURL = try makeURL(host: host, port: port, path: "/ccapi")
        let (rootData, rootResp) = try await session.data(from: rootURL)
        try validateHTTP(rootResp, data: rootData)

        var supportedVersions: [String] = []
        if let json = try? JSONSerialization.jsonObject(with: rootData) as? [String: Any] {
            supportedVersions = Array(json.keys).sorted()
            if supportedVersions.contains("ver120") {
                contentsVersionPrefix = "ver120"
            } else if supportedVersions.contains("ver110") {
                contentsVersionPrefix = "ver110"
            } else {
                contentsVersionPrefix = "ver100"
            }
            apiVersionPrefix = supportedVersions.contains("ver100") ? "ver100" : (supportedVersions.first ?? "ver100")
        }

        // Fetch device information
        var productName = "Canon EOS (CCAPI)"
        var firmware = ""
        var serial = ""
        if let infoURL = try? makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/deviceinformation"),
           let (infoData, infoResp) = try? await session.data(from: infoURL),
           (infoResp as? HTTPURLResponse)?.statusCode == 200,
           let infoJSON = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any] {
            productName = (infoJSON["productname"] as? String) ?? productName
            firmware = (infoJSON["firmwareversion"] as? String) ?? ""
            serial = (infoJSON["serialnumber"] as? String) ?? ""
        }

        // Fetch battery status
        var battery = "—"
        if let batURL = try? makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/devicestatus/battery"),
           let (batData, batResp) = try? await session.data(from: batURL),
           (batResp as? HTTPURLResponse)?.statusCode == 200,
           let batJSON = try? JSONSerialization.jsonObject(with: batData) as? [String: Any],
           let level = batJSON["level"] as? String {
            battery = level.uppercased()
        }

        return CameraDeviceInfo(
            productName: productName,
            firmwareVersion: firmware,
            serialNumber: serial,
            ipAddress: host,
            transportMode: .ccapi,
            batteryLevel: battery,
            supportedAPIVersions: supportedVersions
        )
    }

    public func startLiveView(host: String, port: Int, size: String = "medium") async throws {
        let url = try makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/liveview")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = [
            "liveviewsize": size,
            "cameradisplay": "on"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data)
    }

    public func stopLiveView(host: String, port: Int) async {
        guard let url = try? makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/liveview") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "liveviewsize": "off",
            "cameradisplay": "on"
        ])
        _ = try? await session.data(for: request)
    }

    public func fetchLiveViewFrame(host: String, port: Int) async throws -> Data {
        let url = try makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/liveview/flip")
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data)
        guard data.count > 100 else {
            throw CanonMonitorServiceError.liveViewUnavailable
        }
        return data
    }

    public func fetchShootingSettings(host: String, port: Int) async throws -> CameraExposureTelemetry {
        let url = try makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/settings")
        let (data, response) = try await session.data(from: url)
        try validateHTTP(response, data: data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CanonMonitorServiceError.decodingFailed("settings JSON 格式异常")
        }

        func readSetting(_ key: String, fallback: String) -> (value: String, ability: [String]) {
            guard let block = json[key] as? [String: Any] else { return (fallback, []) }
            let val = (block["value"] as? String) ?? fallback
            let ability = (block["ability"] as? [String]) ?? []
            return (val, ability)
        }

        let iso = readSetting("iso", fallback: "AUTO")
        let tv = readSetting("tv", fallback: "1/125")
        let av = readSetting("av", fallback: "f/2.8")
        let exp = readSetting("exposure", fallback: "0.0")
        let wb = readSetting("wb", fallback: "awb")
        let mode = readSetting("shootingmodedial", fallback: "M")

        return CameraExposureTelemetry(
            iso: iso.value.uppercased(),
            shutterSpeed: tv.value,
            aperture: av.value.hasPrefix("f") ? av.value : "f/\(av.value)",
            exposureCompensation: exp.value,
            whiteBalance: wb.value.uppercased(),
            shootingMode: mode.value.uppercased(),
            isRecording: false,
            liveFPS: 0,
            availableISOs: iso.ability,
            availableShutters: tv.ability,
            availableApertures: av.ability,
            availableWBs: wb.ability
        )
    }

    public func updateSetting(host: String, port: Int, settingKey: String, value: String) async throws {
        let url = try makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/settings/\(settingKey)")
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["value": value])
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data)
    }

    public func triggerShutter(host: String, port: Int) async throws {
        let url = try makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/control/shutterbutton")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "af": true
        ])
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data)
    }

    public func toggleMovieRecord(host: String, port: Int, start: Bool) async throws {
        let url = try makeURL(host: host, port: port, path: "/ccapi/\(apiVersionPrefix)/shooting/control/recbutton")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "action": start ? "start" : "stop"
        ])
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data)
    }

    public func listContents(host: String, port: Int, maxItems: Int = 60) async throws -> [CameraStorageItem] {
        let rootURL = try makeURL(host: host, port: port, path: "/ccapi/\(contentsVersionPrefix)/contents")
        let (rootData, rootResp) = try await session.data(from: rootURL)
        try validateHTTP(rootResp, data: rootData)

        let storageURLs = extractURLStrings(from: rootData)
        var results: [CameraStorageItem] = []

        for storageStr in storageURLs {
            guard let storageURL = URL(string: storageStr),
                  let (dirData, dirResp) = try? await session.data(from: storageURL),
                  (dirResp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let folderURLs = extractURLStrings(from: dirData)

            for folderStr in folderURLs.reversed() {
                guard let folderURL = URL(string: folderStr),
                      let (fileData, fileResp) = try? await session.data(from: folderURL),
                      (fileResp as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let fileURLs = extractURLStrings(from: fileData)
                let dirName = folderURL.lastPathComponent

                for fileStr in fileURLs.reversed() {
                    guard let fileURL = URL(string: fileStr) else { continue }
                    let filename = fileURL.lastPathComponent
                    let ext = fileURL.pathExtension.lowercased()
                    let isVideo = ["mp4", "mov", "crm", "mxf"].contains(ext)
                    let isRAW = ["cr3", "cr2", "crm", "dng"].contains(ext)

                    var thumbComponents = URLComponents(url: fileURL, resolvingAgainstBaseURL: false)
                    thumbComponents?.queryItems = [URLQueryItem(name: "kind", value: "thumbnail")]

                    results.append(CameraStorageItem(
                        id: fileStr,
                        filename: filename,
                        directory: dirName,
                        fileSizeBytes: nil,
                        assetType: isVideo ? .video : .photo,
                        isRAW: isRAW,
                        thumbnailURL: thumbComponents?.url,
                        downloadURL: fileURL
                    ))
                    if results.count >= maxItems {
                        return results
                    }
                }
            }
        }
        return results
    }

    public func fetchThumbnailData(url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }
        return data
    }

    public func downloadFile(from remoteURL: URL, filename: String) async throws -> URL {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let targetDir = baseDir.appendingPathComponent("VeyoMobile/CameraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let destination = targetDir.appendingPathComponent(filename)
        let (tempURL, response) = try await session.download(from: remoteURL)
        try validateHTTP(response, data: nil)
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return destination
    }

    private func extractURLStrings(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        if let paths = json["path"] as? [String] {
            return paths
        }
        if let urls = json["url"] as? [String] {
            return urls
        }
        return []
    }

    private func validateHTTP(_ response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else {
            throw CanonMonitorServiceError.invalidEndpoint
        }
        guard (200...299).contains(http.statusCode) else {
            let msg: String
            if let data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = json["message"] as? String {
                msg = detail
            } else {
                msg = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            }
            throw CanonMonitorServiceError.httpError(http.statusCode, msg)
        }
    }
}

// MARK: - Canon PTP/IP (TCP 15740 over Wi-Fi)

/// Lightweight CIPA DC-005 PTP/IP client using Network.framework (`NWConnection`).
/// Enables connecting to Canon EOS R6 V / R6 II over Wi-Fi Remote Control without CCAPI activation.
public actor CanonPTPIPClient {
    private var commandConnection: NWConnection?
    private var transactionID: UInt32 = 1
    private var sessionOpen = false

    public init() {}

    public func connect(host: String, port: Int = 15740) async throws -> CameraDeviceInfo {
        disconnect()

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            throw CanonMonitorServiceError.invalidEndpoint
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.commandConnection = connection

        try await waitUntilReady(connection: connection)

        // 1. Send Init_Command_Request (Type = 0x00000001)
        let initPacket = buildInitCommandRequest(friendlyName: "VeyoMobile")
        try await send(data: initPacket, on: connection)

        // 2. Read Init_Command_Ack (Type = 0x00000002)
        let ackPayload = try await readPTPIPPacket(from: connection)
        guard ackPayload.count >= 8 else {
            throw CanonMonitorServiceError.ptpipFailed("握手响应过短")
        }
        let packetType = ackPayload.readUInt32LE(at: 4)
        guard packetType == 0x0000_0002 else {
            throw CanonMonitorServiceError.ptpipFailed("相机拒绝了 PTP/IP 配对请求（请在相机 Wi-Fi 菜单确认连接）")
        }

        // Parse camera friendly name (UTF-16LE starting at offset 28)
        let cameraName: String = {
            guard ackPayload.count > 30 else { return "Canon EOS (PTP/IP)" }
            let nameSlice = ackPayload.subdata(in: 28..<ackPayload.count)
            let decoded = String(data: nameSlice, encoding: .utf16LittleEndian)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            return decoded.isEmpty ? "Canon EOS (PTP/IP)" : decoded
        }()

        // 3. OpenSession (OpCode 0x1002, sessionID = 1)
        _ = try? await sendOperation(opCode: 0x1002, params: [1], on: connection)
        sessionOpen = true

        // 4. Enable Canon Remote Mode (0x9114, param 1) + Event Mode (0x9115, param 1)
        _ = try? await sendOperation(opCode: 0x9114, params: [1], on: connection)
        _ = try? await sendOperation(opCode: 0x9115, params: [1], on: connection)

        return CameraDeviceInfo(
            productName: cameraName,
            firmwareVersion: "PTP/IP",
            serialNumber: "",
            ipAddress: host,
            transportMode: .ptpip,
            batteryLevel: "Wi-Fi",
            supportedAPIVersions: ["PTP/IP 1.0"]
        )
    }

    public func fetchLiveViewFrame() async throws -> Data {
        guard let connection = commandConnection, sessionOpen else {
            throw CanonMonitorServiceError.ptpipFailed("未建立 PTP/IP 会话")
        }
        // Canon EOS_GetViewFinderData (0x9153, param 0x00100000)
        let payload = try await sendOperation(opCode: 0x9153, params: [0x0010_0000], on: connection)
        // Locate embedded JPEG SOI (0xFF 0xD8) ... EOI (0xFF 0xD9)
        if let jpeg = extractJPEG(from: payload) {
            return jpeg
        }
        throw CanonMonitorServiceError.liveViewUnavailable
    }

    public func triggerShutter() async throws {
        guard let connection = commandConnection, sessionOpen else {
            throw CanonMonitorServiceError.ptpipFailed("未建立 PTP/IP 会话")
        }
        // Canon EOS_RemoteReleaseOn (0x9128, full press = 2) -> Off (0x9129)
        _ = try await sendOperation(opCode: 0x9128, params: [2, 0], on: connection)
        try? await Task.sleep(for: .milliseconds(120))
        _ = try? await sendOperation(opCode: 0x9129, params: [2], on: connection)
    }

    public func disconnect() {
        commandConnection?.cancel()
        commandConnection = nil
        sessionOpen = false
    }

    private func waitUntilReady(connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = LockedFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.trySet() { continuation.resume() }
                case .failed(let err):
                    if resumed.trySet() {
                        continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed(err.localizedDescription))
                    }
                case .cancelled:
                    if resumed.trySet() {
                        continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed("连接已取消"))
                    }
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "com.veyo.ptpip.net"))

            DispatchQueue.global().asyncAfter(deadline: .now() + 5.0) {
                if resumed.trySet() {
                    connection.cancel()
                    continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed("连接超时（请确认手机已连入相机 Wi-Fi 热点）"))
                }
            }
        }
    }

    private func send(data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func receiveExact(_ length: Int, from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed(error.localizedDescription))
                } else if let data, data.count == length {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed("相机已断开连接"))
                } else {
                    continuation.resume(throwing: CanonMonitorServiceError.ptpipFailed("数据包不完整"))
                }
            }
        }
    }

    private func readPTPIPPacket(from connection: NWConnection) async throws -> Data {
        let header = try await receiveExact(4, from: connection)
        let totalLength = Int(header.readUInt32LE(at: 0))
        guard totalLength >= 8, totalLength <= 16 * 1024 * 1024 else {
            throw CanonMonitorServiceError.ptpipFailed("异常的数据包长度：\(totalLength)")
        }
        let body = try await receiveExact(totalLength - 4, from: connection)
        var full = Data(capacity: totalLength)
        full.append(header)
        full.append(body)
        return full
    }

    private func sendOperation(opCode: UInt16, params: [UInt32], on connection: NWConnection) async throws -> Data {
        let txID = transactionID
        transactionID &+= 1

        var packet = Data()
        let length = UInt32(18 + params.count * 4)
        packet.appendLE(length)
        packet.appendLE(UInt32(0x0000_0006)) // Cmd_Request
        packet.appendLE(UInt32(0x0000_0001)) // DataPhaseInfo: no data out
        packet.appendLE(opCode)
        packet.appendLE(txID)
        for p in params {
            packet.appendLE(p)
        }
        try await send(data: packet, on: connection)

        var accumulatedData = Data()
        for _ in 0..<64 {
            let resp = try await readPTPIPPacket(from: connection)
            guard resp.count >= 8 else { continue }
            let type = resp.readUInt32LE(at: 4)
            switch type {
            case 0x0000_0007: // Cmd_Response
                return accumulatedData
            case 0x0000_0009: // Start_Data_Packet
                continue
            case 0x0000_000A, 0x0000_000C: // Data_Packet / End_Data_Packet
                if resp.count > 12 {
                    accumulatedData.append(resp.subdata(in: 12..<resp.count))
                }
            default:
                continue
            }
        }
        return accumulatedData
    }

    private func buildInitCommandRequest(friendlyName: String) -> Data {
        var nameData = Data()
        for scalar in friendlyName.utf16 {
            nameData.appendLE(scalar)
        }
        nameData.appendLE(UInt16(0)) // null terminator

        // Fixed deterministic GUID for VeyoMobile
        let guidBytes: [UInt8] = [
            0x56, 0x45, 0x59, 0x4F, 0x4D, 0x4F, 0x42, 0x49,
            0x4C, 0x45, 0x32, 0x30, 0x32, 0x36, 0x52, 0x36
        ]
        let totalLength = UInt32(8 + 16 + nameData.count + 4)
        var data = Data(capacity: Int(totalLength))
        data.appendLE(totalLength)
        data.appendLE(UInt32(0x0000_0001)) // Init_Command_Request
        data.append(contentsOf: guidBytes)
        data.append(nameData)
        data.appendLE(UInt32(0x0001_0000)) // Protocol version 1.0
        return data
    }

    private func extractJPEG(from data: Data) -> Data? {
        guard data.count > 4 else { return nil }
        var startIdx: Int?
        for i in 0..<(data.count - 1) {
            if data[i] == 0xFF && data[i + 1] == 0xD8 {
                startIdx = i
                break
            }
        }
        guard let start = startIdx else { return nil }
        for j in stride(from: data.count - 2, through: start + 2, by: -1) {
            if data[j] == 0xFF && data[j + 1] == 0xD9 {
                return data.subdata(in: start..<(j + 2))
            }
        }
        return data.subdata(in: start..<data.count)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}

// MARK: - Built-In C-Log3 Mock Monitor Frame Generator

/// Renders a realistic flat C-Log3-style animated test frame with sharp edges (for focus peaking),
/// bright highlight sweep (for zebra), and color patches (for verifying LUT restoration).
public enum MockMonitorFrameGenerator {
    public static func renderFrame(phase: Double, isRecording: Bool) -> CGImage? {
        let width = 960
        let height = 540
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Flat C-Log3 low-contrast sky-to-mountain backdrop (lifted blacks ~0.18, rolled highlights ~0.78)
        let skyColors = [
            CGColor(red: 0.34, green: 0.41, blue: 0.48, alpha: 1.0),
            CGColor(red: 0.56, green: 0.53, blue: 0.49, alpha: 1.0),
            CGColor(red: 0.28, green: 0.30, blue: 0.32, alpha: 1.0)
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: skyColors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }

        // Animated golden sun / specular highlight (triggers Zebra > 92%)
        let sunX = CGFloat(width) * (0.30 + 0.40 * (0.5 + 0.5 * sin(phase * 0.6)))
        let sunY = CGFloat(height) * 0.66
        let sunColors = [
            CGColor(red: 0.99, green: 0.97, blue: 0.93, alpha: 1.0),
            CGColor(red: 0.88, green: 0.78, blue: 0.64, alpha: 0.55),
            CGColor(red: 0.60, green: 0.54, blue: 0.46, alpha: 0.0)
        ] as CFArray
        if let sunGrad = CGGradient(colorsSpace: colorSpace, colors: sunColors, locations: [0.0, 0.35, 1.0]) {
            ctx.drawRadialGradient(
                sunGrad,
                startCenter: CGPoint(x: sunX, y: sunY),
                startRadius: 8,
                endCenter: CGPoint(x: sunX, y: sunY),
                endRadius: 150,
                options: []
            )
        }

        // Crisp mountain silhouette + sharp focus chart lines (ideal for Focus Peaking verification)
        ctx.setFillColor(red: 0.22, green: 0.24, blue: 0.26, alpha: 1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: 0))
        ctx.addLine(to: CGPoint(x: 0, y: 210))
        ctx.addLine(to: CGPoint(x: 190, y: 310))
        ctx.addLine(to: CGPoint(x: 370, y: 235))
        ctx.addLine(to: CGPoint(x: 600, y: 355))
        ctx.addLine(to: CGPoint(x: 820, y: 245))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: 290))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: 0))
        ctx.closePath()
        ctx.fillPath()

        // High-contrast sharpness target reticle in center
        ctx.setStrokeColor(red: 0.82, green: 0.84, blue: 0.86, alpha: 0.85)
        ctx.setLineWidth(2.0)
        let cx = CGFloat(width) * 0.5
        let cy = CGFloat(height) * 0.48
        ctx.strokeEllipse(in: CGRect(x: cx - 44, y: cy - 44, width: 88, height: 88))
        ctx.move(to: CGPoint(x: cx - 68, y: cy))
        ctx.addLine(to: CGPoint(x: cx - 18, y: cy))
        ctx.move(to: CGPoint(x: cx + 18, y: cy))
        ctx.addLine(to: CGPoint(x: cx + 68, y: cy))
        ctx.move(to: CGPoint(x: cx, y: cy - 68))
        ctx.addLine(to: CGPoint(x: cx, y: cy - 18))
        ctx.move(to: CGPoint(x: cx, y: cy + 18))
        ctx.addLine(to: CGPoint(x: cx, y: cy + 68))
        ctx.strokePath()

        // ColorChecker-style flat log swatches at lower-left to make LUT changes unmistakable
        let swatches: [(CGFloat, CGFloat, CGFloat)] = [
            (0.62, 0.45, 0.38), // skin light
            (0.42, 0.55, 0.65), // sky cyan
            (0.45, 0.56, 0.40), // foliage green
            (0.66, 0.40, 0.42), // red
            (0.72, 0.64, 0.38), // warm yellow
            (0.32, 0.46, 0.52)  // teal shadow
        ]
        for (idx, c) in swatches.enumerated() {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 0.92)
            let rect = CGRect(x: 34 + CGFloat(idx) * 38, y: 28, width: 32, height: 22)
            ctx.fill(rect)
            ctx.setStrokeColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 0.5)
            ctx.setLineWidth(1)
            ctx.stroke(rect)
        }

        // Subtle animated pulse dot when recording
        if isRecording {
            let alpha = 0.55 + 0.45 * sin(phase * 4.0)
            ctx.setFillColor(red: 0.95, green: 0.20, blue: 0.20, alpha: alpha)
            ctx.fillEllipse(in: CGRect(x: CGFloat(width) - 44, y: CGFloat(height) - 44, width: 16, height: 16))
        }

        return ctx.makeImage()
    }
}
