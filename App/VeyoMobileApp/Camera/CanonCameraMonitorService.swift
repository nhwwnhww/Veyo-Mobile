import CoreGraphics
import Darwin
import Foundation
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
            "无效的相机 URL、IP 或端口地址。"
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

// MARK: - Self-Signed HTTPS & Optional Digest Auth Delegate for Canon CCAPI

private final class CanonCCAPISessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var username: String = ""
    private var password: String = ""

    func setCredentials(username: String, password: String) {
        lock.lock()
        self.username = username
        self.password = password
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    private func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            // Canon CCAPI on EOS R6 V / R6 Mark II serves HTTPS on port 443 using a camera self-signed certificate.
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        if method == NSURLAuthenticationMethodHTTPDigest || method == NSURLAuthenticationMethodHTTPBasic {
            lock.lock()
            let user = username
            let pass = password
            lock.unlock()
            if !user.isEmpty || !pass.isEmpty {
                let cred = URLCredential(user: user, password: pass, persistence: .forSession)
                completionHandler(.useCredential, cred)
                return
            }
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

// MARK: - Endpoint Parser & Active Interface Discovery

public struct ResolvedCCAPIEndpoint: Equatable, Sendable {
    public let scheme: String      // "https" or "http"
    public let hostLiteral: String // IPv4 or bracketed IPv6 with optional %25iface scope
    public let displayHost: String
    public let port: Int

    public func makeURL(path: String, queryItems: [URLQueryItem]? = nil) throws -> URL {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let sep = "://"
        var raw = "\(scheme)\(sep)\(hostLiteral):\(port)\(normalizedPath)"
        if let queryItems, !queryItems.isEmpty {
            let queryStr = queryItems.compactMap { item -> String? in
                guard let v = item.value else { return item.name }
                return "\(item.name)=\(v)"
            }.joined(separator: "&")
            if !queryStr.isEmpty {
                raw += "?\(queryStr)"
            }
        }
        guard let url = URL(string: raw) else {
            throw CanonMonitorServiceError.invalidEndpoint
        }
        return url
    }
}

private enum NetworkInterfaceHelper {
    /// Returns active UP+RUNNING IPv6-capable interface names on iOS (Wi-Fi en0, hotspot bridge100, USB Ethernet enX, etc.).
    static func activeIPv6InterfaceNames() -> [String] {
        var names: [String] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return ["en0", "en1", "en2", "en3", "en4", "en5", "bridge100"]
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET6) {
                let name = String(cString: current.pointee.ifa_name)
                if !name.hasPrefix("pdp_ip") && !name.hasPrefix("utun") && !name.hasPrefix("awdl") && !names.contains(name) {
                    names.append(name)
                }
            }
            ptr = current.pointee.ifa_next
        }

        let preferred = ["en0", "en1", "en2", "en3", "en4", "en5", "en6", "bridge100"]
        for p in preferred where !names.contains(p) {
            names.append(p)
        }
        return names
    }

    /// Returns the iPhone's current Wi-Fi (`en0`) IPv4 address (preferring DHCP over link-local 169.254.x.x).
    static func localWiFiIPv4Address() -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else { return nil }
        defer { freeifaddrs(ifaddrPointer) }

        var linkLocalFallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                if name == "en0" {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(decoding: hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if !ip.isEmpty {
                            if !ip.hasPrefix("169.254.") {
                                return ip
                            } else if linkLocalFallback == nil {
                                linkLocalFallback = ip
                            }
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return linkLocalFallback
    }

    /// Returns a compact diagnostic list of all active non-loopback IPv4 interfaces.
    static func allActiveIPv4Summary() -> String {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else { return "无" }
        defer { freeifaddrs(ifaddrPointer) }

        var entries: [String] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(decoding: hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.isEmpty {
                        entries.append("\(name)=\(ip)")
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return entries.isEmpty ? "无活动IPv4网卡" : entries.joined(separator: ", ")
    }
}

// MARK: - Canon CCAPI (HTTP/HTTPS REST over Wi-Fi or USB-LAN)

/// Official Canon Camera Control API (CCAPI) client supporting:
/// - HTTPS (port 443) with camera self-signed TLS certificate
/// - HTTP (port 8080) legacy CCAPI fallback
/// - IPv4 and IPv6 Link-Local (fe80::) with automatic iOS interface scope probing
/// - Full URL input pasted straight from the camera screen
public actor CanonCCAPIClient {
    private let delegate: CanonCCAPISessionDelegate
    private let session: URLSession
    private var activeEndpoint: ResolvedCCAPIEndpoint?
    private var apiVersionPrefix: String = "ver100"
    private var contentsVersionPrefix: String = "ver110"
    private var advertisedPaths: [String] = []

    public init() {
        let del = CanonCCAPISessionDelegate()
        self.delegate = del
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.5
        config.timeoutIntervalForResource = 30.0
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config, delegate: del, delegateQueue: nil)
    }

    public func setCredentials(username: String, password: String) {
        delegate.setCredentials(username: username, password: password)
    }

    public func probeDevice(
        rawHostOrURL: String,
        port: Int,
        preferHTTPS: Bool = true
    ) async throws -> (info: CameraDeviceInfo, endpoint: ResolvedCCAPIEndpoint) {
        let candidates = buildCandidateEndpoints(rawInput: rawHostOrURL, fallbackPort: port, preferHTTPS: preferHTTPS)
        guard !candidates.isEmpty else {
            throw CanonMonitorServiceError.invalidEndpoint
        }

        var lastError: Error = CanonMonitorServiceError.invalidEndpoint
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                let rootURL = try candidate.makeURL(path: "/ccapi")
                var req = URLRequest(url: rootURL)
                req.timeoutInterval = 3.0
                let (rootData, rootResp) = try await session.data(for: req)
                try validateHTTP(rootResp, data: rootData, path: "/ccapi")

                self.activeEndpoint = candidate
                var supportedVersions: [String] = []
                var discoveredPaths: [String] = []
                if let json = try? JSONSerialization.jsonObject(with: rootData) as? [String: Any] {
                    supportedVersions = Array(json.keys).sorted()
                    for ver in supportedVersions {
                        if let entries = json[ver] as? [[String: Any]] {
                            for entry in entries {
                                if let p = entry["path"] as? String {
                                    discoveredPaths.append(p)
                                } else if let u = entry["url"] as? String, let parsed = URL(string: u), !parsed.path.isEmpty {
                                    discoveredPaths.append(parsed.path)
                                }
                            }
                        }
                    }
                    if supportedVersions.contains("ver120") {
                        contentsVersionPrefix = "ver120"
                    } else if supportedVersions.contains("ver110") {
                        contentsVersionPrefix = "ver110"
                    } else {
                        contentsVersionPrefix = supportedVersions.last ?? "ver100"
                    }
                    apiVersionPrefix = supportedVersions.contains("ver100") ? "ver100" : (supportedVersions.first ?? "ver100")
                }
                self.advertisedPaths = discoveredPaths

                var productName = "Canon EOS (CCAPI)"
                var firmware = ""
                var serial = ""
                let infoPath = resolvePath(suffix: "/deviceinformation")
                if let infoURL = try? candidate.makeURL(path: infoPath),
                   let (infoData, infoResp) = try? await session.data(from: infoURL),
                   (infoResp as? HTTPURLResponse)?.statusCode == 200,
                   let infoJSON = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any] {
                    productName = (infoJSON["productname"] as? String) ?? productName
                    firmware = (infoJSON["firmwareversion"] as? String) ?? ""
                    serial = (infoJSON["serialnumber"] as? String) ?? ""
                }

                var battery = "—"
                let batPath = resolvePath(suffix: "/devicestatus/battery")
                if let batURL = try? candidate.makeURL(path: batPath),
                   let (batData, batResp) = try? await session.data(from: batURL),
                   (batResp as? HTTPURLResponse)?.statusCode == 200,
                   let batJSON = try? JSONSerialization.jsonObject(with: batData) as? [String: Any],
                   let level = batJSON["level"] as? String {
                    battery = level.uppercased()
                }

                let info = CameraDeviceInfo(
                    productName: productName,
                    firmwareVersion: firmware,
                    serialNumber: serial,
                    ipAddress: candidate.displayHost,
                    transportMode: .ccapi,
                    batteryLevel: battery,
                    supportedAPIVersions: supportedVersions
                )
                return (info, candidate)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    private func resolvePath(suffix: String, fallbackVersion: String? = nil) -> String {
        let normalizedSuffix = suffix.hasPrefix("/") ? suffix : "/\(suffix)"
        let matches = advertisedPaths.filter { $0.hasSuffix(normalizedSuffix) }.sorted()
        if let best = matches.last {
            return best
        }
        let ver = fallbackVersion ?? apiVersionPrefix
        return "/ccapi/\(ver)\(normalizedSuffix)"
    }

    private func buildCandidateEndpoints(
        rawInput: String,
        fallbackPort: Int,
        preferHTTPS: Bool
    ) -> [ResolvedCCAPIEndpoint] {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var explicitScheme: String?
        var explicitPort: Int?
        var extractedHost = trimmed

        let httpsPrefix = "https" + "://"
        let httpPrefix = "http" + "://"
        if extractedHost.lowercased().hasPrefix(httpsPrefix) {
            explicitScheme = "https"
            extractedHost = String(extractedHost.dropFirst(httpsPrefix.count))
        } else if extractedHost.lowercased().hasPrefix(httpPrefix) {
            explicitScheme = "http"
            extractedHost = String(extractedHost.dropFirst(httpPrefix.count))
        }

        if let slashIdx = extractedHost.firstIndex(of: "/") {
            extractedHost = String(extractedHost[..<slashIdx])
        }

        let isIPv6: Bool
        var bareHost: String
        if extractedHost.hasPrefix("[") {
            isIPv6 = true
            if let closeBracket = extractedHost.firstIndex(of: "]") {
                bareHost = String(extractedHost[extractedHost.index(after: extractedHost.startIndex)..<closeBracket])
                let remainder = extractedHost[extractedHost.index(after: closeBracket)...]
                if remainder.hasPrefix(":"), let p = Int(remainder.dropFirst()), p > 0 {
                    explicitPort = p
                }
            } else {
                bareHost = extractedHost.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
            }
        } else if extractedHost.filter({ $0 == ":" }).count >= 2 {
            isIPv6 = true
            bareHost = extractedHost
        } else {
            isIPv6 = false
            if let colonIdx = extractedHost.lastIndex(of: ":"),
               let p = Int(extractedHost[extractedHost.index(after: colonIdx)...]), p > 0 {
                explicitPort = p
                bareHost = String(extractedHost[..<colonIdx])
            } else {
                bareHost = extractedHost
            }
        }

        bareHost = bareHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bareHost.isEmpty else { return [] }

        var schemePorts: [(String, Int)] = []
        if let explicitScheme {
            let p = explicitPort ?? (explicitScheme == "https" ? 443 : 8080)
            schemePorts.append((explicitScheme, p))
        } else if let explicitPort {
            let primaryScheme = explicitPort == 443 ? "https" : (preferHTTPS ? "https" : "http")
            schemePorts.append((primaryScheme, explicitPort))
            let altScheme = primaryScheme == "https" ? "http" : "https"
            schemePorts.append((altScheme, explicitPort))
        } else if fallbackPort == 443 || (fallbackPort <= 0 && preferHTTPS) {
            schemePorts.append(("https", 443))
            schemePorts.append(("http", 8080))
        } else if fallbackPort == 8080 {
            schemePorts.append(("http", 8080))
            schemePorts.append(("https", 443))
        } else {
            schemePorts.append((preferHTTPS ? "https" : "http", fallbackPort))
            schemePorts.append(("https", 443))
            schemePorts.append(("http", 8080))
        }

        var hostLiterals: [String] = []
        if isIPv6 {
            let lower = bareHost.lowercased()
            if lower.hasPrefix("fe80:") && !bareHost.contains("%") {
                let interfaces = NetworkInterfaceHelper.activeIPv6InterfaceNames()
                for iface in interfaces {
                    hostLiterals.append("[\(bareHost)%25\(iface)]")
                }
                hostLiterals.append("[\(bareHost)]")
            } else {
                let encoded = bareHost.replacingOccurrences(of: "%", with: "%25")
                    .replacingOccurrences(of: "%2525", with: "%25")
                hostLiterals.append("[\(encoded)]")
            }
        } else {
            hostLiterals.append(bareHost)
        }

        var results: [ResolvedCCAPIEndpoint] = []
        for (scheme, p) in schemePorts {
            for literal in hostLiterals {
                results.append(ResolvedCCAPIEndpoint(
                    scheme: scheme,
                    hostLiteral: literal,
                    displayHost: bareHost,
                    port: p
                ))
            }
        }
        return results
    }

    private func requireEndpoint() throws -> ResolvedCCAPIEndpoint {
        guard let activeEndpoint else {
            throw CanonMonitorServiceError.invalidEndpoint
        }
        return activeEndpoint
    }

    public func startLiveView(size: String = "medium") async throws {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/shooting/liveview")
        let url = try ep.makeURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: String] = [
            "liveviewsize": size,
            "cameradisplay": "on"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data, path: path)
    }

    public func stopLiveView() async {
        let path = resolvePath(suffix: "/shooting/liveview")
        guard let ep = activeEndpoint,
              let url = try? ep.makeURL(path: path) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "liveviewsize": "off",
            "cameradisplay": "on"
        ])
        _ = try? await session.data(for: request)
        activeEndpoint = nil
    }

    public func fetchLiveViewFrame() async throws -> Data {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/shooting/liveview/flip")
        let url = try ep.makeURL(path: path)
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data, path: path)
        guard data.count > 100 else {
            throw CanonMonitorServiceError.liveViewUnavailable
        }
        return data
    }

    public func fetchShootingSettings() async throws -> CameraExposureTelemetry {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/shooting/settings")
        let url = try ep.makeURL(path: path)
        let (data, response) = try await session.data(from: url)
        try validateHTTP(response, data: data, path: path)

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

    public func updateSetting(settingKey: String, value: String) async throws {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/shooting/settings/\(settingKey)")
        let url = try ep.makeURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["value": value])
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data, path: path)
    }

    public func triggerShutter() async throws {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/shooting/control/shutterbutton")
        let url = try ep.makeURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "af": true
        ])
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data, path: path)
    }

    public func toggleMovieRecord(start: Bool) async throws {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/shooting/control/recbutton")
        let url = try ep.makeURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "action": start ? "start" : "stop"
        ])
        let (data, response) = try await session.data(for: request)
        try validateHTTP(response, data: data, path: path)
    }

    public func listContents(maxItems: Int = 60) async throws -> [CameraStorageItem] {
        let ep = try requireEndpoint()
        let path = resolvePath(suffix: "/contents", fallbackVersion: contentsVersionPrefix)
        let rootURL = try ep.makeURL(path: path)
        let (rootData, rootResp) = try await session.data(from: rootURL)
        try validateHTTP(rootResp, data: rootData, path: path)

        let storageURLs = extractURLStrings(from: rootData)
        var results: [CameraStorageItem] = []

        for storageStr in storageURLs {
            guard let storageURL = resolveReturnedURL(storageStr, endpoint: ep),
                  let (dirData, dirResp) = try? await session.data(from: storageURL),
                  (dirResp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let folderURLs = extractURLStrings(from: dirData)

            for folderStr in folderURLs.reversed() {
                guard let folderURL = resolveReturnedURL(folderStr, endpoint: ep),
                      let (fileData, fileResp) = try? await session.data(from: folderURL),
                      (fileResp as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let fileURLs = extractURLStrings(from: fileData)
                let dirName = folderURL.lastPathComponent

                for fileStr in fileURLs.reversed() {
                    guard let fileURL = resolveReturnedURL(fileStr, endpoint: ep) else { continue }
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

    private func resolveReturnedURL(_ raw: String, endpoint: ResolvedCCAPIEndpoint) -> URL? {
        if raw.hasPrefix("/") {
            return try? endpoint.makeURL(path: raw)
        }
        if let parsed = URL(string: raw), let path = parsed.path.isEmpty ? nil : parsed.path {
            if endpoint.hostLiteral.contains("%25") {
                return try? endpoint.makeURL(path: path)
            }
            return parsed
        }
        return nil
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
        try validateHTTP(response, data: nil, path: remoteURL.path)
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

    private func validateHTTP(_ response: URLResponse, data: Data?, path: String? = nil) throws {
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
            let suffix = path.map { " [\($0)]" } ?? ""
            throw CanonMonitorServiceError.httpError(http.statusCode, "\(msg)\(suffix)")
        }
    }
}

// MARK: - Direct POSIX TCP Socket Bound to Wi-Fi (en0) for Internet-less Camera APs

/// Direct BSD TCP socket bound to `en0` via `IP_BOUND_IF`.
/// Bypasses iOS `NWConnection` path-satisfaction `ENETDOWN (error 50)` on Internet-less camera APs
/// while guaranteeing packets never leak onto cellular (`pdp_ip0`).
private final class POSIXTCPSocket: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    deinit {
        close()
    }

    static func connect(
        host: String,
        port: Int,
        bindToWiFiInterface: Bool = true,
        timeoutSeconds: Double = 3.0
    ) throws -> POSIXTCPSocket {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard sock >= 0 else {
            throw CanonMonitorServiceError.ptpipFailed("创建 Socket 失败 (errno=\(Darwin.errno))")
        }

        var closedOnError = true
        defer {
            if closedOnError { Darwin.close(sock) }
        }

        var one: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

        if bindToWiFiInterface {
            var ifIndex = if_nametoindex("en0")
            if ifIndex != 0 {
                _ = setsockopt(sock, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
            }
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(clamping: port).bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            throw CanonMonitorServiceError.invalidEndpoint
        }

        // Non-blocking connect with poll() timeout
        let origFlags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, origFlags | O_NONBLOCK)

        let connectResult: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectResult < 0 {
            let err = Darwin.errno
            if err != EINPROGRESS {
                throw CanonMonitorServiceError.ptpipFailed(Self.describeErrno(err, host: host))
            }

            var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
            let timeoutMs = Int32(max(200, timeoutSeconds * 1000))
            let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
            if pollRes == 0 {
                throw CanonMonitorServiceError.ptpipFailed("\(host) 连接超时 (ETIMEDOUT)")
            } else if pollRes < 0 {
                throw CanonMonitorServiceError.ptpipFailed(Self.describeErrno(Darwin.errno, host: host))
            }

            var soError: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(sock, SOL_SOCKET, SO_ERROR, &soError, &soLen)
            if soError != 0 {
                throw CanonMonitorServiceError.ptpipFailed(Self.describeErrno(soError, host: host))
            }
        }

        // Restore blocking mode with 5s send/recv timeouts and 256KB receive buffer for bursty LiveView JPEGs
        _ = fcntl(sock, F_SETFL, origFlags & ~O_NONBLOCK)
        var rcvBuf: Int32 = 262_144
        _ = setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        closedOnError = false
        return POSIXTCPSocket(fd: sock)
    }

    private static func describeErrno(_ code: Int32, host: String) -> String {
        let msg = String(cString: strerror(code))
        switch code {
        case EPERM, EACCES:
            return "\(host) 被系统拦截 (errno=\(code) \(msg))，请打开 iOS「设置 → 微影 → 本地网络」权限"
        case ENETDOWN, EHOSTUNREACH, ENETUNREACH:
            return "\(host) 不可达 (errno=\(code) \(msg))，请确认已连入相机 Wi-Fi 热点且开启「本地网络」"
        case ECONNREFUSED:
            return "\(host) 拒绝连接 (errno=\(code) \(msg))"
        default:
            return "\(host) 连接失败 (errno=\(code) \(msg))"
        }
    }

    private func currentFD() throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else {
            throw CanonMonitorServiceError.ptpipFailed("连接已关闭")
        }
        return fd
    }

    func sendAll(_ data: Data) throws {
        let sock = try currentFD()
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(sock, base.advanced(by: sent), data.count - sent, 0)
                if n > 0 {
                    sent += n
                } else if n < 0 && Darwin.errno == EINTR {
                    continue
                } else {
                    let err = Darwin.errno
                    throw CanonMonitorServiceError.ptpipFailed("发送失败 (errno=\(err) \(String(cString: strerror(err))))")
                }
            }
        }
    }

    func receiveExact(_ length: Int) throws -> Data {
        let sock = try currentFD()
        guard length > 0 else { return Data() }
        var buffer = Data(count: length)
        try buffer.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var received = 0
            while received < length {
                let n = Darwin.recv(sock, base.advanced(by: received), length - received, 0)
                if n > 0 {
                    received += n
                } else if n == 0 {
                    throw CanonMonitorServiceError.ptpipFailed("相机已断开连接")
                } else if Darwin.errno == EINTR {
                    continue
                } else {
                    let err = Darwin.errno
                    throw CanonMonitorServiceError.ptpipFailed("接收超时或断开 (errno=\(err) \(String(cString: strerror(err))))")
                }
            }
        }
        return buffer
    }

    func close() {
        lock.lock()
        let sock = fd
        fd = -1
        lock.unlock()
        if sock >= 0 {
            _ = Darwin.shutdown(sock, SHUT_RDWR)
            _ = Darwin.close(sock)
        }
    }
}

// MARK: - Canon PTP/IP (TCP 15740 over Wi-Fi — Dual Socket Command + Event)

public actor CanonPTPIPClient {
    private let ioQueue = DispatchQueue(label: "com.veyo.ptpip.posix")
    private var commandSocket: POSIXTCPSocket?
    private var eventSocket: POSIXTCPSocket?
    private var transactionID: UInt32 = 1
    private var sessionOpen = false
    private var currentQuality: CameraLiveViewQuality = .smooth
    private var pcSmallSupported: Bool? = nil
    private var isCommandLocked = false
    private var commandWaiters: [CheckedContinuation<Void, Never>] = []

    /// Non-reentrant FIFO lock preventing concurrent PTP/IP commands (e.g. 0x9110 quality switch
    /// or 0x9128 shutter) from interleaving TCP bytes with an in-flight 0x9153 LiveView pull.
    private func withCommandLock<T: Sendable>(_ body: () async throws -> T) async rethrows -> T {
        if isCommandLocked {
            await withCheckedContinuation { continuation in
                commandWaiters.append(continuation)
            }
        } else {
            isCommandLocked = true
        }
        defer {
            if !commandWaiters.isEmpty {
                let next = commandWaiters.removeFirst()
                next.resume()
            } else {
                isCommandLocked = false
            }
        }
        return try await body()
    }

    // Must match the 16-byte persistent device ID sent during Canon BLE Camera Connect pairing (0x03)
    private static let persistentGUIDKey = "veyo.canonBLE.persistentDeviceID16"

    public init() {}

    public static func currentWiFiIPv4Address() -> String? {
        NetworkInterfaceHelper.localWiFiIPv4Address()
    }

    public static func isOnCameraWiFiSubnet() -> Bool {
        guard let ip = NetworkInterfaceHelper.localWiFiIPv4Address() else { return false }
        return ip.hasPrefix("192.168.1.")
    }

    private func runSocketIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func connect(
        host: String,
        port: Int = 15740,
        quality: CameraLiveViewQuality = .smooth,
        onLog: (@Sendable (String) -> Void)? = nil
    ) async throws -> CameraDeviceInfo {
        disconnect()
        self.currentQuality = quality
        self.pcSmallSupported = nil

        guard port > 0 && port <= 65535 else {
            throw CanonMonitorServiceError.invalidEndpoint
        }

        // Wait up to 4s for iPhone Wi-Fi (en0) to finish DHCP after joining camera AP
        var localIP = NetworkInterfaceHelper.localWiFiIPv4Address()
        if localIP == nil {
            onLog?("PTP/IP 等待手机 Wi-Fi 获取 IP (DHCP)…")
            for _ in 0..<10 {
                try Task.checkCancellation()
                try? await Task.sleep(for: .milliseconds(400))
                if let ip = NetworkInterfaceHelper.localWiFiIPv4Address() {
                    localIP = ip
                    break
                }
            }
        }
        onLog?("PTP/IP 网卡: \(NetworkInterfaceHelper.allActiveIPv4Summary())")

        var candidateHosts: [String] = []
        func addCandidate(_ ip: String) {
            let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != localIP, !candidateHosts.contains(trimmed) else { return }
            candidateHosts.append(trimmed)
        }
        addCandidate(host)
        if let localIP {
            let parts = localIP.split(separator: ".")
            if parts.count == 4 {
                let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
                addCandidate("\(prefix).2")
                addCandidate("\(prefix).1")
            }
        }
        addCandidate("192.168.1.2")
        addCandidate("192.168.1.1")
        onLog?("PTP/IP POSIX(en0) 探测: \(candidateHosts.joined(separator: ", ")):\(port)")

        // 1. Open Command Socket via direct en0-bound POSIX TCP socket with retry (handles slow DHCP)
        var resolvedHost = host
        var cmdSock: POSIXTCPSocket?
        var lastConnectError: Error = CanonMonitorServiceError.ptpipFailed("连接超时")
        outer: for attempt in 1...5 {
            if attempt > 1, let refreshedIP = NetworkInterfaceHelper.localWiFiIPv4Address(), refreshedIP != localIP {
                localIP = refreshedIP
                onLog?("PTP/IP 网卡已更新: \(NetworkInterfaceHelper.allActiveIPv4Summary())")
            }
            for candidate in candidateHosts {
                try Task.checkCancellation()
                do {
                    let sock = try await runSocketIO {
                        try POSIXTCPSocket.connect(host: candidate, port: port, bindToWiFiInterface: true, timeoutSeconds: 2.2)
                    }
                    resolvedHost = candidate
                    cmdSock = sock
                    break outer
                } catch {
                    lastConnectError = error
                    onLog?("PTP/IP 尝试 \(candidate): \(error.localizedDescription)")
                }
            }
            if attempt < 5 {
                onLog?("PTP/IP 第 \(attempt) 轮未通，1.2 秒后重试…")
                try? await Task.sleep(for: .milliseconds(1200))
            }
        }
        guard var activeCmdSock = cmdSock else {
            throw lastConnectError
        }
        self.commandSocket = activeCmdSock
        onLog?("PTP/IP TCP 已连通 \(resolvedHost):\(port)")

        // 1b. Init Command Handshake with automatic retry on Busy (0x0002) and mixed-endian GUID fallback on Rejected (0x0001)
        let primaryGUID = persistentClientGUID()
        let mixedEndianGUID = swapGUIDToMixedEndian(primaryGUID)
        let guidHex = primaryGUID.prefix(6).map { String(format: "%02x", $0) }.joined()
        onLog?("PTP/IP 发送 InitCmdReq (GUID=\(guidHex)…)")

        let handshakeAttempts: [(label: String, guid: Data)] = [
            ("原始GUID", primaryGUID),
            ("混合端序GUID", mixedEndianGUID),
            ("原始GUID重试", primaryGUID)
        ]

        var acceptedAck: Data?
        var lastRejectReason: UInt32 = 0
        for (idx, attemptSpec) in handshakeAttempts.enumerated() {
            if idx > 0 {
                activeCmdSock.close()
                try? await Task.sleep(for: .milliseconds(lastRejectReason == 0x0002 ? 1200 : 250))
                let reconnectHost = resolvedHost
                activeCmdSock = try await runSocketIO {
                    try POSIXTCPSocket.connect(host: reconnectHost, port: port, bindToWiFiInterface: true, timeoutSeconds: 3.0)
                }
                self.commandSocket = activeCmdSock
                onLog?("PTP/IP 握手重试 (\(attemptSpec.label))…")
            }

            let initPacket = buildInitCommandRequest(friendlyName: "VeyoMobile", guid: attemptSpec.guid)
            try await send(data: initPacket, on: activeCmdSock)

            let ackPayload = try await readPTPIPPacket(from: activeCmdSock)
            guard ackPayload.count >= 12 else {
                throw CanonMonitorServiceError.ptpipFailed("握手响应过短")
            }
            let packetType = ackPayload.readUInt32LE(at: 4)
            if packetType == 0x0000_0002 {
                onLog?(String(format: "PTP/IP InitCmdAck 成功 (%@, %dB)", attemptSpec.label, ackPayload.count))
                acceptedAck = ackPayload
                break
            } else if packetType == 0x0000_0005 {
                let reason = ackPayload.readUInt32LE(at: 8)
                lastRejectReason = reason
                onLog?(String(format: "PTP/IP InitFail(%@) reason=0x%08X", attemptSpec.label, reason))
                continue
            } else {
                onLog?(String(format: "PTP/IP 未知握手响应 type=0x%04X (%dB)", packetType, ackPayload.count))
                throw CanonMonitorServiceError.ptpipFailed("相机返回异常握手包（type=0x\(String(format: "%X", packetType))）")
            }
        }

        guard let ackPayload = acceptedAck else {
            let reasonHint: String
            switch lastRejectReason {
            case 0x0000_0001:
                reasonHint = "配对 ID 不匹配 (reason=0x1)：请在相机「连接至智能手机 → 添加要连接的设备」重新蓝牙配对一次，让机身同步当前设备的配对 ID"
            case 0x0000_0002:
                reasonHint = "相机正忙 (reason=0x2)：请等待 2 秒后再点「建立 PTP/IP 取景」"
            default:
                reasonHint = String(format: "type=0x5, reason=0x%X", lastRejectReason)
            }
            throw CanonMonitorServiceError.ptpipFailed("相机拒绝了 PTP/IP 配对请求（\(reasonHint)）")
        }

        let connectionNumber = ackPayload.readUInt32LE(at: 8)
        let cameraName: String = {
            guard ackPayload.count > 30 else { return "Canon EOS (PTP/IP)" }
            let nameSlice = ackPayload.subdata(in: 28..<ackPayload.count)
            let decoded = String(data: nameSlice, encoding: .utf16LittleEndian)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
            return decoded.isEmpty ? "Canon EOS (PTP/IP)" : decoded
        }()

        // 2. Open Event Socket (required by Canon EOS cameras in Camera Connect / Wi-Fi mode)
        let targetHost = resolvedHost
        let evtSock = try await runSocketIO {
            try POSIXTCPSocket.connect(host: targetHost, port: port, bindToWiFiInterface: true, timeoutSeconds: 4.0)
        }
        self.eventSocket = evtSock

        let initEventPacket = buildInitEventRequest(connectionNumber: connectionNumber)
        try await send(data: initEventPacket, on: evtSock)

        let eventAck = try await readPTPIPPacket(from: evtSock)
        guard eventAck.count >= 8, eventAck.readUInt32LE(at: 4) == 0x0000_0004 else {
            throw CanonMonitorServiceError.ptpipFailed("相机拒绝了 PTP/IP 事件通道握手")
        }
        onLog?("PTP/IP Event 通道握手成功")

        // 3. OpenSession (0x1002), SetRemoteMode (0x9114), SetEventMode (0x9115), Enable EVF LiveView
        let openResult = try await sendOperation(opCode: 0x1002, params: [1], on: activeCmdSock)
        onLog?(String(format: "PTP/IP OpenSession=0x%04X", openResult.responseCode))
        if openResult.responseCode != 0x2001 && openResult.responseCode != 0x201E {
            throw CanonMonitorServiceError.ptpipFailed(String(format: "OpenSession 失败 (0x%04X)", openResult.responseCode))
        }
        sessionOpen = true

        let remoteRes = try? await sendOperation(opCode: 0x9114, params: [1], on: activeCmdSock)
        let eventRes = try? await sendOperation(opCode: 0x9115, params: [1], on: activeCmdSock)
        _ = try? await sendOperation(opCode: 0x9116, params: [], on: activeCmdSock)
        // Enable LiveView (Evf_Mode 0xD1B1 = 1, Evf_OutputDevice 0xD1B0 = TFT+PC_Small(0x09) or TFT+PC(0x03))
        let evfModeRes = try? await sendSetDevicePropValueEx(propCode: 0xD1B1, value: 1, on: activeCmdSock)
        let outResult = await applyOutputDevice(for: quality, on: activeCmdSock, onLog: onLog)
        onLog?(String(
            format: "PTP/IP EVF 初始化: Remote=0x%04X Event=0x%04X Mode=0x%04X Out(0x%X)=0x%04X",
            remoteRes?.responseCode ?? 0,
            eventRes?.responseCode ?? 0,
            evfModeRes ?? 0,
            outResult.appliedDevice,
            outResult.responseCode
        ))

        return CameraDeviceInfo(
            productName: cameraName,
            firmwareVersion: "PTP/IP · 双通道",
            serialNumber: "",
            ipAddress: resolvedHost,
            transportMode: .ptpip,
            batteryLevel: "Wi-Fi",
            supportedAPIVersions: ["PTP/IP 1.0"]
        )
    }

    public func pollCameraEvents() async {
        await withCommandLock {
            guard let socket = commandSocket, sessionOpen else { return }
            _ = try? await sendOperation(opCode: 0x9116, params: [], on: socket)
        }
    }

    public func enableLiveViewOutput() async {
        await withCommandLock {
            guard let socket = commandSocket, sessionOpen else { return }
            _ = try? await sendSetDevicePropValueEx(propCode: 0xD1B1, value: 1, on: socket)
            _ = await applyOutputDevice(for: currentQuality, on: socket, onLog: nil)
        }
    }

    /// Live-switches between Canon `PC_Small` (low-res high-FPS, 0x09) and `PC` (high-res, 0x03).
    /// Serialized via `withCommandLock` so it never corrupts an in-flight `0x9153` frame pull.
    /// Returns true if the camera accepted hardware `PC_Small` for `.smooth` (or `0x03` for `.highQuality`).
    @discardableResult
    public func setLiveViewQuality(
        _ quality: CameraLiveViewQuality,
        onLog: (@Sendable (String) -> Void)? = nil
    ) async -> Bool {
        currentQuality = quality
        return await withCommandLock {
            guard let socket = commandSocket, sessionOpen else { return true }
            if quality == .smooth, pcSmallSupported == false {
                return false
            }
            let result = await applyOutputDevice(for: quality, on: socket, onLog: onLog)
            if quality == .smooth {
                return result.appliedDevice == 0x09
            }
            return result.responseCode == 0x2001
        }
    }

    private func applyOutputDevice(
        for quality: CameraLiveViewQuality,
        on socket: POSIXTCPSocket,
        onLog: (@Sendable (String) -> Void)?
    ) async -> (appliedDevice: UInt32, responseCode: UInt16) {
        if quality == .smooth && pcSmallSupported != false {
            let res9 = (try? await sendSetDevicePropValueEx(propCode: 0xD1B0, value: 0x09, on: socket)) ?? 0
            if res9 == 0x2001 {
                pcSmallSupported = true
                _ = try? await sendOperation(opCode: 0x9116, params: [], on: socket)
                let msg = "PTP/IP 切换流畅流: Evf_OutputDevice=0x09 (TFT+PC_Small)"
                print("[VeyoLV] \(msg)")
                onLog?(msg)
                return (0x09, res9)
            }
            pcSmallSupported = false
            let res3 = (try? await sendSetDevicePropValueEx(propCode: 0xD1B0, value: 0x03, on: socket)) ?? 0
            _ = try? await sendOperation(opCode: 0x9116, params: [], on: socket)
            let msg = String(format: "PTP/IP 机身未接受 PC_Small(0x%04X)，保持 0x03 标准流", res9)
            print("[VeyoLV] \(msg)")
            onLog?(msg)
            return (0x03, res3)
        } else {
            let res3 = (try? await sendSetDevicePropValueEx(propCode: 0xD1B0, value: 0x03, on: socket)) ?? 0
            _ = try? await sendOperation(opCode: 0x9116, params: [], on: socket)
            let msg = String(format: "PTP/IP 高清标准流: Evf_OutputDevice=0x03 (resp=0x%04X)", res3)
            print("[VeyoLV] \(msg)")
            onLog?(msg)
            return (0x03, res3)
        }
    }

    public struct PTPIPLiveViewPacket: Sendable {
        public let jpegData: Data
        public let afFrames: [CameraAFFrame]
        public let diagnosticSummary: String?
        public let afActivitySnapshot: String?
    }

    public func fetchLiveViewFrame(onDiagnostic: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        try await fetchLiveViewPacket(onDiagnostic: onDiagnostic).jpegData
    }

    public func fetchLiveViewPacket(onDiagnostic: (@Sendable (String) -> Void)? = nil) async throws -> PTPIPLiveViewPacket {
        try await withCommandLock {
            guard let socket = commandSocket, sessionOpen else {
                throw CanonMonitorServiceError.ptpipFailed("未建立 PTP/IP 会话")
            }
            // Canon EOS Utility sends 3 UInt32 parameters: [0x00200000, 0, 0] (30-byte packet)
            let result = try await sendOperation(opCode: 0x9153, params: [0x0020_0000, 0, 0], on: socket)
            let parsed = parseLiveViewPayload(result.data)
            if let jpeg = parsed.jpegData {
                return PTPIPLiveViewPacket(
                    jpegData: jpeg,
                    afFrames: parsed.afFrames,
                    diagnosticSummary: parsed.diagnosticSummary,
                    afActivitySnapshot: parsed.afActivitySnapshot
                )
            }
            onDiagnostic?(String(format: "PTP/IP 0x9153 resp=0x%04X data=%dB", result.responseCode, result.data.count))
            throw CanonMonitorServiceError.liveViewUnavailable
        }
    }

    private func parseLiveViewPayload(_ data: Data) -> (jpegData: Data?, afFrames: [CameraAFFrame], diagnosticSummary: String?, afActivitySnapshot: String?) {
        var jpegSegment: Data?
        var sensorWidth: UInt32 = 0
        var sensorHeight: UInt32 = 0
        var visibleWidth: UInt32 = 0
        var visibleHeight: UInt32 = 0
        var fallbackCoordW: UInt32 = 0
        var fallbackCoordH: UInt32 = 0
        var legacyAFSegments: [(id: UInt32, data: Data)] = []
        var digicXAFSegments: [(id: UInt32, data: Data)] = []
        var seenSegmentIDs: [String] = []

        var offset = 0
        while offset + 8 <= data.count {
            let segLen = Int(data.readUInt32LE(at: offset))
            let segID = data.readUInt32LE(at: offset + 4)
            guard segLen >= 8, offset + segLen <= data.count else { break }

            if segID != 0x01 {
                if segID != 0x03 && segID != 0x11 && segLen >= 16 {
                    let wordCount = min(6, (segLen - 8) / 4)
                    let words = (0..<wordCount).map { idx in
                        String(format: "%X", data.readUInt32LE(at: offset + 8 + idx * 4))
                    }.joined(separator: "/")
                    seenSegmentIDs.append(String(format: "0x%X(%dB:%@)", segID, segLen, words))
                } else {
                    seenSegmentIDs.append(String(format: "0x%X(%dB)", segID, segLen))
                }
            }

            switch segID {
            case 0x01:
                if segLen > 8 {
                    let slice = data.subdata(in: (offset + 8)..<(offset + segLen))
                    jpegSegment = extractJPEG(from: slice) ?? slice
                }
            case 0x0E:
                if segLen >= 16 {
                    sensorWidth = data.readUInt32LE(at: offset + 8)
                    sensorHeight = data.readUInt32LE(at: offset + 12)
                }
            case 0x05:
                if segLen >= 16 {
                    visibleWidth = data.readUInt32LE(at: offset + 8)
                    visibleHeight = data.readUInt32LE(at: offset + 12)
                }
            case 0x06:
                if segLen >= 16 {
                    let w = data.readUInt32LE(at: offset + 8)
                    let h = data.readUInt32LE(at: offset + 12)
                    if w >= 640 && w <= 12000 && h >= 480 && h <= 12000 {
                        fallbackCoordW = w
                        fallbackCoordH = h
                    }
                }
            case 0x08, 0x09:
                // Legacy EOS Touch/Face AF frame segment (absent on DIGIC X EOS R6 V)
                if segLen >= 28 {
                    legacyAFSegments.append((segID, data.subdata(in: offset..<(offset + segLen))))
                }
            case 0x15, 0x18, 0x1C, 0x1D, 0x1F:
                // DIGIC X Dual Pixel CMOS AF II candidate segments (all 0 or 0xFFFF/0xFFFFFFFF when idle)
                if segLen >= 12 {
                    digicXAFSegments.append((segID, data.subdata(in: offset..<(offset + segLen))))
                }
            default:
                break
            }

            offset += segLen
        }

        let resolvedJPEG = jpegSegment ?? extractJPEG(from: data)
        let rawRefW = sensorWidth > 0 ? sensorWidth : (visibleWidth > 0 ? visibleWidth : fallbackCoordW)
        let rawRefH = sensorHeight > 0 ? sensorHeight : (visibleHeight > 0 ? visibleHeight : fallbackCoordH)
        let refW = Double(rawRefW > 0 ? rawRefW : 6000)
        let refH = Double(rawRefH > 0 ? rawRefH : 4000)

        var frames: [CameraAFFrame] = []
        var afDiagParts: [String] = []

        // 1. Legacy 0x08 / 0x09 parser
        for entry in legacyAFSegments {
            let seg = entry.data
            let statusRaw = seg.readUInt32LE(at: 12)
            let mappedStatus = mapCanonAFStatus(statusRaw)

            let candidateStarts: [(start: Int, count: Int)] = {
                let c16 = Int(seg.readUInt32LE(at: 16))
                let max20 = max(0, (seg.count - 20) / 16)
                if max20 > 0 && c16 > 0 && c16 <= max20 {
                    return [(20, c16)]
                }
                if max20 > 0 {
                    return [(20, min(max20, 4)), (16, min(max(0, (seg.count - 16) / 16), 4))]
                }
                let max16 = max(0, (seg.count - 16) / 16)
                return max16 > 0 ? [(16, min(max16, 4))] : []
            }()

            var parsedForSeg = 0
            for spec in candidateStarts where parsedForSeg == 0 {
                for i in 0..<spec.count {
                    let base = spec.start + i * 16
                    guard base + 16 <= seg.count else { break }
                    let rx = Double(seg.readUInt32LE(at: base))
                    let ry = Double(seg.readUInt32LE(at: base + 4))
                    let rw = Double(seg.readUInt32LE(at: base + 8))
                    let rh = Double(seg.readUInt32LE(at: base + 12))
                    guard rw >= 20, rh >= 20, rw <= refW, rh <= refH, rx + rw <= refW * 1.05, ry + rh <= refH * 1.05 else {
                        continue
                    }
                    let norm = CGRect(
                        x: min(max(rx / refW, 0), 1),
                        y: min(max(ry / refH, 0), 1),
                        width: min(max(rw / refW, 0.02), 1),
                        height: min(max(rh / refH, 0.02), 1)
                    )
                    frames.append(CameraAFFrame(
                        normalizedRect: norm,
                        status: mappedStatus,
                        rawStatusCode: statusRaw,
                        isPrimary: frames.isEmpty
                    ))
                    parsedForSeg += 1
                }
            }
            if parsedForSeg > 0 || entry.id == 0x08 {
                afDiagParts.append(String(format: "AF(0x%X)[st=0x%X,n=%d]", entry.id, statusRaw, parsedForSeg))
            }
        }

        // 2. DIGIC X AF candidate scanner & focus-moment snapshot latch (0x15 / 0x18 / 0x1C / 0x1D / 0x1F)
        func isIdleWord(_ w: UInt32) -> Bool {
            w == 0 || w == 0xFFFF || w == 0xFFFFFFFF
        }

        var activeDigicX: [(id: UInt32, data: Data, words: [UInt32])] = []
        var isDigicXLocked = false
        for entry in digicXAFSegments {
            let payloadWords = max(0, (entry.data.count - 8) / 4)
            guard payloadWords > 0 else { continue }
            var words: [UInt32] = []
            words.reserveCapacity(payloadWords)
            var hasNonIdle = false
            for idx in 0..<payloadWords {
                let w = entry.data.readUInt32LE(at: 8 + idx * 4)
                words.append(w)
                if !isIdleWord(w) {
                    hasNonIdle = true
                }
            }
            if hasNonIdle {
                activeDigicX.append((entry.id, entry.data, words))
                if entry.id == 0x1D {
                    isDigicXLocked = true
                }
            }
        }

        var afSnapshot: String? = nil
        if !activeDigicX.isEmpty {
            let dumpParts = activeDigicX.map { item -> String in
                // Trim trailing idle padding while keeping up to 16 UInt32 words for compact inspection
                var lastActiveIdx = item.words.count - 1
                while lastActiveIdx > 0 && isIdleWord(item.words[lastActiveIdx]) {
                    lastActiveIdx -= 1
                }
                let count = min(16, lastActiveIdx + 1)
                let hexWords = item.words.prefix(count).map { String(format: "%X", $0) }.joined(separator: "/")
                return String(format: "0x%X(%dB:%@)", item.id, item.data.count, hexWords)
            }
            afSnapshot = "AF快照[ref=\(rawRefW)x\(rawRefH),vis=\(visibleWidth)x\(visibleHeight)]: \(dumpParts.joined(separator: ", "))"

            if frames.isEmpty {
                let digicStatus: CameraAFStatus = isDigicXLocked ? .locked : .tracking
                let gridCandidates: [(w: Double, h: Double)] = {
                    var grids: [(Double, Double)] = [(refW, refH)]
                    if visibleWidth > 0 && visibleHeight > 0 && (visibleWidth != rawRefW || visibleHeight != rawRefH) {
                        grids.append((Double(visibleWidth), Double(visibleHeight)))
                    }
                    return grids
                }()

                let scanOrder: [UInt32] = [0x1C, 0x1F, 0x18, 0x15]
                for targetID in scanOrder {
                    guard let item = activeDigicX.first(where: { $0.id == targetID }) else { continue }
                    let seg = item.data
                    var matchedInSeg = 0

                    // Pass A: UInt32 (x, y, w, h) quads
                    var pos = 8
                    while pos + 16 <= seg.count && frames.count < 8 {
                        let rx = Double(seg.readUInt32LE(at: pos))
                        let ry = Double(seg.readUInt32LE(at: pos + 4))
                        let rw = Double(seg.readUInt32LE(at: pos + 8))
                        let rh = Double(seg.readUInt32LE(at: pos + 12))
                        if let norm = validateDigicXBox(rx: rx, ry: ry, rw: rw, rh: rh, grids: gridCandidates) {
                            if !frames.contains(where: { abs($0.normalizedRect.minX - norm.minX) < 0.01 && abs($0.normalizedRect.minY - norm.minY) < 0.01 }) {
                                frames.append(CameraAFFrame(normalizedRect: norm, status: digicStatus, rawStatusCode: targetID, isPrimary: frames.isEmpty))
                                matchedInSeg += 1
                            }
                            pos += 16
                        } else {
                            pos += 4
                        }
                    }

                    // Pass B: UInt16 (x, y, w, h) quads fallback
                    if matchedInSeg == 0 {
                        var pos16 = 8
                        while pos16 + 8 <= seg.count && frames.count < 8 {
                            let rx = Double(seg.readUInt16LE(at: pos16))
                            let ry = Double(seg.readUInt16LE(at: pos16 + 2))
                            let rw = Double(seg.readUInt16LE(at: pos16 + 4))
                            let rh = Double(seg.readUInt16LE(at: pos16 + 6))
                            if let norm = validateDigicXBox(rx: rx, ry: ry, rw: rw, rh: rh, grids: gridCandidates) {
                                if !frames.contains(where: { abs($0.normalizedRect.minX - norm.minX) < 0.01 && abs($0.normalizedRect.minY - norm.minY) < 0.01 }) {
                                    frames.append(CameraAFFrame(normalizedRect: norm, status: digicStatus, rawStatusCode: targetID, isPrimary: frames.isEmpty))
                                    matchedInSeg += 1
                                }
                                pos16 += 8
                            } else {
                                pos16 += 2
                            }
                        }
                    }

                    if matchedInSeg > 0 {
                        afDiagParts.append(String(format: "AFX(0x%X)[n=%d]", targetID, matchedInSeg))
                        break
                    }
                }
            }
        }

        let summary: String? = seenSegmentIDs.isEmpty
            ? nil
            : "LV段: \(seenSegmentIDs.joined(separator: ","))" + (afDiagParts.isEmpty ? "" : " · \(afDiagParts.joined(separator: ","))")
        return (resolvedJPEG, frames, summary, afSnapshot)
    }

    private func validateDigicXBox(rx: Double, ry: Double, rw: Double, rh: Double, grids: [(w: Double, h: Double)]) -> CGRect? {
        guard rw >= 40, rh >= 40, rw <= rh * 5.0, rh <= rw * 5.0 else { return nil }
        for grid in grids {
            guard rw < grid.w * 0.85, rh < grid.h * 0.85,
                  rx + rw <= grid.w * 1.02, ry + rh <= grid.h * 1.02 else {
                continue
            }
            return CGRect(
                x: min(max(rx / grid.w, 0), 1),
                y: min(max(ry / grid.h, 0), 1),
                width: min(max(rw / grid.w, 0.02), 1),
                height: min(max(rh / grid.h, 0.02), 1)
            )
        }
        return nil
    }

    private func mapCanonAFStatus(_ raw: UInt32) -> CameraAFStatus {
        if raw == 0x00 { return .standby }
        if raw == 0x02 || raw == 0xFF { return .failed }
        if (raw & 0x01) != 0 || raw == 0x10 || raw == 0x11 { return .locked }
        return .tracking
    }

    public func triggerShutter() async throws {
        try await withCommandLock {
            guard let socket = commandSocket, sessionOpen else {
                throw CanonMonitorServiceError.ptpipFailed("未建立 PTP/IP 会话")
            }
            _ = try await sendOperation(opCode: 0x9128, params: [2, 0], on: socket)
            try? await Task.sleep(for: .milliseconds(120))
            _ = try? await sendOperation(opCode: 0x9129, params: [2], on: socket)
        }
    }

    public func disconnect() {
        eventSocket?.close()
        eventSocket = nil
        commandSocket?.close()
        commandSocket = nil
        sessionOpen = false
        pcSmallSupported = nil
        while !commandWaiters.isEmpty {
            let waiter = commandWaiters.removeFirst()
            waiter.resume()
        }
        isCommandLocked = false
    }

    private func send(data: Data, on socket: POSIXTCPSocket) async throws {
        try await runSocketIO {
            try socket.sendAll(data)
        }
    }

    private func receiveExact(_ length: Int, from socket: POSIXTCPSocket) async throws -> Data {
        try await runSocketIO {
            try socket.receiveExact(length)
        }
    }

    private func readPTPIPPacket(from socket: POSIXTCPSocket) async throws -> Data {
        let header = try await receiveExact(4, from: socket)
        let totalLength = Int(header.readUInt32LE(at: 0))
        guard totalLength >= 8, totalLength <= 16 * 1024 * 1024 else {
            throw CanonMonitorServiceError.ptpipFailed("异常的数据包长度：\(totalLength)")
        }
        let body = try await receiveExact(totalLength - 4, from: socket)
        var full = Data(capacity: totalLength)
        full.append(header)
        full.append(body)
        return full
    }

    private func sendSetDevicePropValueEx(propCode: UInt32, value: UInt32, on socket: POSIXTCPSocket) async throws -> UInt16 {
        let txID = transactionID
        transactionID &+= 1

        // 1. Operation Request (dataPhase = 2 = host-to-camera)
        var opPacket = Data()
        opPacket.appendLE(UInt32(18))
        opPacket.appendLE(UInt32(0x0000_0006))
        opPacket.appendLE(UInt32(0x0000_0002))
        opPacket.appendLE(UInt16(0x9110))
        opPacket.appendLE(txID)
        try await send(data: opPacket, on: socket)

        // 2. Start Data Packet (0x0009, 12-byte payload)
        var startData = Data()
        startData.appendLE(UInt32(20))
        startData.appendLE(UInt32(0x0000_0009))
        startData.appendLE(txID)
        startData.appendLE(UInt32(12))
        startData.appendLE(UInt32(0))
        try await send(data: startData, on: socket)

        // 3. End Data Packet (0x000C): [12][propCode][value]
        var endData = Data()
        endData.appendLE(UInt32(24))
        endData.appendLE(UInt32(0x0000_000C))
        endData.appendLE(txID)
        endData.appendLE(UInt32(12))
        endData.appendLE(propCode)
        endData.appendLE(value)
        try await send(data: endData, on: socket)

        // 4. Operation Response (0x0007)
        for _ in 0..<8 {
            let resp = try await readPTPIPPacket(from: socket)
            guard resp.count >= 8 else { continue }
            if resp.readUInt32LE(at: 4) == 0x0000_0007 {
                return resp.count >= 10 ? UInt16(resp.readUInt32LE(at: 8) & 0xFFFF) : 0x2001
            }
        }
        return 0x2000
    }

    private func sendOperation(opCode: UInt16, params: [UInt32], on socket: POSIXTCPSocket) async throws -> (responseCode: UInt16, data: Data) {
        let txID = transactionID
        transactionID &+= 1

        var packet = Data()
        let length = UInt32(18 + params.count * 4)
        packet.appendLE(length)
        packet.appendLE(UInt32(0x0000_0006))
        packet.appendLE(UInt32(0x0000_0001))
        packet.appendLE(opCode)
        packet.appendLE(txID)
        for p in params {
            packet.appendLE(p)
        }
        try await send(data: packet, on: socket)

        var accumulatedData = Data()
        for _ in 0..<64 {
            let resp = try await readPTPIPPacket(from: socket)
            guard resp.count >= 8 else { continue }
            let type = resp.readUInt32LE(at: 4)
            switch type {
            case 0x0000_0007:
                let code = resp.count >= 10 ? UInt16(resp.readUInt32LE(at: 8) & 0xFFFF) : 0x2001
                return (code, accumulatedData)
            case 0x0000_0009:
                if resp.count >= 16 {
                    let expected = Int(resp.readUInt32LE(at: 12))
                    if expected > 0 && expected <= 8 * 1024 * 1024 {
                        accumulatedData.reserveCapacity(expected)
                    }
                }
                continue
            case 0x0000_000A, 0x0000_000C:
                if resp.count > 12 {
                    accumulatedData.append(resp.subdata(in: 12..<resp.count))
                }
            default:
                continue
            }
        }
        return (0x2000, accumulatedData)
    }

    private func persistentClientGUID() -> Data {
        if let saved = UserDefaults.standard.data(forKey: Self.persistentGUIDKey), saved.count == 16 {
            return saved
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        UserDefaults.standard.set(data, forKey: Self.persistentGUIDKey)
        return data
    }

    private func swapGUIDToMixedEndian(_ guid: Data) -> Data {
        guard guid.count == 16 else { return guid }
        let b = [UInt8](guid)
        let swapped: [UInt8] = [
            b[3], b[2], b[1], b[0],
            b[5], b[4],
            b[7], b[6],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
        ]
        return Data(swapped)
    }

    private func buildInitCommandRequest(friendlyName: String, guid: Data) -> Data {
        var nameData = Data()
        for scalar in friendlyName.utf16 {
            nameData.appendLE(scalar)
        }
        nameData.appendLE(UInt16(0))

        let totalLength = UInt32(8 + 16 + nameData.count + 4)
        var data = Data(capacity: Int(totalLength))
        data.appendLE(totalLength)
        data.appendLE(UInt32(0x0000_0001))
        data.append(guid)
        data.append(nameData)
        data.appendLE(UInt32(0x0001_0000))
        return data
    }

    private func buildInitEventRequest(connectionNumber: UInt32) -> Data {
        var data = Data(capacity: 12)
        data.appendLE(UInt32(12))
        data.appendLE(UInt32(0x0000_0003))
        data.appendLE(connectionNumber)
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

private extension Data {
    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readUInt16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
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

        let swatches: [(CGFloat, CGFloat, CGFloat)] = [
            (0.62, 0.45, 0.38),
            (0.42, 0.55, 0.65),
            (0.45, 0.56, 0.40),
            (0.66, 0.40, 0.42),
            (0.72, 0.64, 0.38),
            (0.32, 0.46, 0.52)
        ]
        for (idx, c) in swatches.enumerated() {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 0.92)
            let rect = CGRect(x: 34 + CGFloat(idx) * 38, y: 28, width: 32, height: 22)
            ctx.fill(rect)
            ctx.setStrokeColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 0.5)
            ctx.setLineWidth(1)
            ctx.stroke(rect)
        }

        if isRecording {
            let alpha = 0.55 + 0.45 * sin(phase * 4.0)
            ctx.setFillColor(red: 0.95, green: 0.20, blue: 0.20, alpha: alpha)
            ctx.fillEllipse(in: CGRect(x: CGFloat(width) - 44, y: CGFloat(height) - 44, width: 16, height: 16))
        }

        return ctx.makeImage()
    }
}
