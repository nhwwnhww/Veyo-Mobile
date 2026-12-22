import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Metal
import Observation
import UIKit
import VeyoMobileCore
import VeyoVideoEngine

public struct MonitorRGBHistogram: Equatable, Sendable {
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]

    public static let empty = MonitorRGBHistogram(red: [], green: [], blue: [])
    public var isEmpty: Bool { red.isEmpty }
}

private struct MonitorFrameRenderOutput: @unchecked Sendable {
    let image: UIImage?
    let histogram: MonitorRGBHistogram
}

/// GPU-backed CoreImage processor for real-time LUT preview, Focus Peaking, Zebra, and RGB Histogram.
private actor MonitorImageProcessor {
    private let ciContext: CIContext
    private var cachedCubeID: String?
    private var cachedCubeData: Data?
    private var cachedCubeDimension: Int = 0

    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }
    }

    func renderMockFrame(
        phase: Double,
        isRecording: Bool,
        config: MonitorOverlayConfig
    ) -> MonitorFrameRenderOutput {
        guard let cg = MockMonitorFrameGenerator.renderFrame(phase: phase, isRecording: isRecording) else {
            return MonitorFrameRenderOutput(image: nil, histogram: .empty)
        }
        return process(sourceCGImage: cg, config: config)
    }

    func process(
        jpegData: Data,
        config: MonitorOverlayConfig,
        computeHistogram shouldComputeHistogram: Bool = true,
        fastDownsample: Bool = false
    ) -> MonitorFrameRenderOutput {
        let needsGPUFilters = (!config.isHoldingOriginal && config.lutSelection.isActive)
            || config.showFocusPeaking
            || config.showZebra
            || (config.rotationQuarterTurns % 4 != 0)

        // Fast path: when no GPU LUT/peaking/zebra/rotation filters are active, decode directly via hardware ImageIO.
        // In smooth mode, use ImageIO DCT thumbnail downsampling (720px) for minimal decode latency & memory bandwidth.
        if !needsGPUFilters {
            let directImage: UIImage?
            if fastDownsample, let src = CGImageSourceCreateWithData(jpegData as CFData, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 720,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let thumbCG = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    directImage = UIImage(cgImage: thumbCG)
                } else {
                    directImage = UIImage(data: jpegData)
                }
            } else {
                directImage = UIImage(data: jpegData)
            }
            if let directImage {
                let histogram: MonitorRGBHistogram
                if config.showHistogram && shouldComputeHistogram,
                   let ci = CIImage(data: jpegData, options: [.applyOrientationProperty: true]) {
                    histogram = computeHistogram(from: ci, bins: 48)
                } else {
                    histogram = .empty
                }
                return MonitorFrameRenderOutput(image: directImage, histogram: histogram)
            }
        }

        if let orientedCI = CIImage(data: jpegData, options: [.applyOrientationProperty: true]) {
            return process(ciImage: orientedCI, fallbackCGImage: nil, config: config, computeHistogram: shouldComputeHistogram)
        }
        if let uiImg = UIImage(data: jpegData), let cg = uiImg.cgImage {
            return process(sourceCGImage: cg, config: config, computeHistogram: shouldComputeHistogram)
        }
        return MonitorFrameRenderOutput(image: nil, histogram: .empty)
    }

    func process(
        sourceCGImage: CGImage,
        config: MonitorOverlayConfig,
        computeHistogram shouldComputeHistogram: Bool = true
    ) -> MonitorFrameRenderOutput {
        process(ciImage: CIImage(cgImage: sourceCGImage), fallbackCGImage: sourceCGImage, config: config, computeHistogram: shouldComputeHistogram)
    }

    private func process(
        ciImage inputImage: CIImage,
        fallbackCGImage: CGImage?,
        config: MonitorOverlayConfig,
        computeHistogram shouldComputeHistogram: Bool
    ) -> MonitorFrameRenderOutput {
        var ciImage = inputImage

        // 0. Apply optional manual 90° rotation steps on top of EXIF orientation
        let turns = ((config.rotationQuarterTurns % 4) + 4) % 4
        switch turns {
        case 1: ciImage = ciImage.oriented(.right)
        case 2: ciImage = ciImage.oriented(.down)
        case 3: ciImage = ciImage.oriented(.left)
        default: break
        }

        // 1. Apply LUT unless user is holding original A/B compare
        if !config.isHoldingOriginal {
            switch config.lutSelection {
            case .none:
                break
            case .builtInCLog3ToRec709:
                let restored = applyCLog3ToRec709(to: ciImage)
                ciImage = blend(original: ciImage, graded: restored, intensity: config.lutIntensity)
            case .importedCube(let id, _):
                if let cubeOut = applyImportedCube(id: id, to: ciImage) {
                    ciImage = blend(original: ciImage, graded: cubeOut, intensity: config.lutIntensity)
                }
            }
        }

        // 2. Compute RGB Histogram on the color-graded image (throttled by caller for high FPS)
        let histogram: MonitorRGBHistogram = (config.showHistogram && shouldComputeHistogram)
            ? computeHistogram(from: ciImage, bins: 48)
            : .empty

        // 3. Apply Focus Peaking (cyan edge highlight)
        if config.showFocusPeaking {
            ciImage = applyFocusPeaking(to: ciImage)
        }

        // 4. Apply Highlight Zebra warning
        if config.showZebra {
            ciImage = applyZebra(to: ciImage, threshold: config.zebraThreshold)
        }

        guard let outCG = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            let fallback = fallbackCGImage.map { UIImage(cgImage: $0) }
            return MonitorFrameRenderOutput(image: fallback, histogram: histogram)
        }
        return MonitorFrameRenderOutput(image: UIImage(cgImage: outCG), histogram: histogram)
    }

    private func applyCLog3ToRec709(to image: CIImage) -> CIImage {
        // S-curve contrast + black-point lift correction + gentle film saturation for Canon Log 3 monitoring
        let toneCurve = CIFilter.toneCurve()
        toneCurve.inputImage = image
        toneCurve.point0 = CGPoint(x: 0.0, y: 0.0)
        toneCurve.point1 = CGPoint(x: 0.22, y: 0.11)
        toneCurve.point2 = CGPoint(x: 0.50, y: 0.52)
        toneCurve.point3 = CGPoint(x: 0.78, y: 0.87)
        toneCurve.point4 = CGPoint(x: 1.0, y: 1.0)

        let curved = toneCurve.outputImage ?? image
        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = curved
        colorControls.saturation = 1.38
        colorControls.contrast = 1.10
        colorControls.brightness = -0.02
        return colorControls.outputImage ?? curved
    }

    private func applyImportedCube(id: String, to image: CIImage) -> CIImage? {
        if cachedCubeID != id {
            guard let lutEntry = VideoLUTStore.lut(withID: id),
                  let parsed = try? CubeLUTParser.parse(url: VideoLUTStore.fileURL(for: lutEntry)) else {
                return nil
            }
            var floats: [Float] = []
            floats.reserveCapacity(parsed.rgbValues.count * 4)
            for rgb in parsed.rgbValues {
                floats.append(min(max(rgb.x, 0), 1))
                floats.append(min(max(rgb.y, 0), 1))
                floats.append(min(max(rgb.z, 0), 1))
                floats.append(1.0)
            }
            cachedCubeID = id
            cachedCubeDimension = parsed.size
            cachedCubeData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        }

        guard let cubeData = cachedCubeData, cachedCubeDimension >= 2 else { return nil }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(cachedCubeDimension)
        filter.cubeData = cubeData
        filter.colorSpace = CGColorSpaceCreateDeviceRGB()
        return filter.outputImage
    }

    private func blend(original: CIImage, graded: CIImage, intensity: Double) -> CIImage {
        let clamped = min(max(intensity, 0.0), 1.0)
        if clamped >= 0.99 { return graded }
        if clamped <= 0.01 { return original }
        let alphaFilter = CIFilter.colorMatrix()
        alphaFilter.inputImage = graded
        alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(clamped))
        guard let weighted = alphaFilter.outputImage else { return graded }
        return weighted.composited(over: original)
    }

    private func applyFocusPeaking(to image: CIImage) -> CIImage {
        let edges = CIFilter.edges()
        edges.inputImage = image
        edges.intensity = 6.5
        guard let edgeImg = edges.outputImage else { return image }

        // Threshold strong edges into bright Tiffany Cyan peaking overlay
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = edgeImg
        matrix.rVector = CIVector(x: 0.05, y: 0.05, z: 0.05, w: 0)
        matrix.gVector = CIVector(x: 0.72, y: 0.72, z: 0.72, w: 0)
        matrix.bVector = CIVector(x: 0.70, y: 0.70, z: 0.70, w: 0)
        matrix.aVector = CIVector(x: 0.85, y: 0.85, z: 0.85, w: 0)
        matrix.biasVector = CIVector(x: -0.25, y: -0.25, z: -0.25, w: -0.58)
        guard let tinted = matrix.outputImage?.cropped(to: image.extent) else { return image }
        return tinted.composited(over: image)
    }

    private func applyZebra(to image: CIImage, threshold: Double) -> CIImage {
        // Highlight pixels above threshold -> amber/red warning tint
        let t = CGFloat(min(max(threshold, 0.70), 0.99))
        let gain: CGFloat = 12.0
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.rVector = CIVector(x: 0.30 * gain, y: 0.59 * gain, z: 0.11 * gain, w: 0)
        matrix.gVector = CIVector(x: 0.10 * gain, y: 0.20 * gain, z: 0.04 * gain, w: 0)
        matrix.bVector = CIVector(x: 0.0, y: 0.0, z: 0.0, w: 0)
        matrix.aVector = CIVector(x: 0.22 * gain, y: 0.44 * gain, z: 0.08 * gain, w: 0)
        matrix.biasVector = CIVector(x: -t * gain + 0.5, y: -t * gain * 0.4, z: 0, w: -t * gain * 0.72)
        guard let warning = matrix.outputImage?.cropped(to: image.extent) else { return image }
        return warning.composited(over: image)
    }

    private func computeHistogram(from image: CIImage, bins: Int) -> MonitorRGBHistogram {
        let sampleW = 96
        let sampleH = 54
        let scaleX = CGFloat(sampleW) / max(1, image.extent.width)
        let scaleY = CGFloat(sampleH) / max(1, image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        var rgba = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        ciContext.render(
            scaled,
            toBitmap: &rgba,
            rowBytes: sampleW * 4,
            bounds: CGRect(x: 0, y: 0, width: sampleW, height: sampleH),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var rBins = [Float](repeating: 0, count: bins)
        var gBins = [Float](repeating: 0, count: bins)
        var bBins = [Float](repeating: 0, count: bins)

        let scale = Float(bins - 1) / 255.0
        let pixelCount = sampleW * sampleH
        for i in 0..<pixelCount {
            let base = i * 4
            rBins[Int(Float(rgba[base]) * scale)] += 1
            gBins[Int(Float(rgba[base + 1]) * scale)] += 1
            bBins[Int(Float(rgba[base + 2]) * scale)] += 1
        }

        let maxVal = max(1.0, max(rBins.max() ?? 1, max(gBins.max() ?? 1, bBins.max() ?? 1)))
        for i in 0..<bins {
            rBins[i] /= maxVal
            gBins[i] /= maxVal
            bBins[i] /= maxVal
        }
        return MonitorRGBHistogram(red: rBins, green: gBins, blue: bBins)
    }
}

// MARK: - MainActor Observable Field Monitor Controller

@MainActor
@Observable
public final class CanonMonitorController {
    private static let savedHostKey = "veyo.canonMonitor.host"
    private static let savedPortKey = "veyo.canonMonitor.port"
    private static let savedModeKey = "veyo.canonMonitor.mode"
    private static let savedPreferHTTPSKey = "veyo.canonMonitor.preferHTTPS"
    private static let savedAuthUserKey = "veyo.canonMonitor.authUser"
    private static let savedLiveViewQualityKey = "veyo.canonMonitor.liveViewQuality"

    public var transportMode: CameraMonitorTransportMode
    public var hostAddress: String
    public var portNumber: Int
    public var preferHTTPS: Bool
    public var authUsername: String
    public var authPassword: String = ""
    public var liveViewQuality: CameraLiveViewQuality
    public var lastFrameKB: Int = 0
    public var latestLVDiagnostic: String = ""
    public var latestAFSnapshot: String = ""
    public var connectionState: CameraConnectionState = .disconnected
    public var telemetry: CameraExposureTelemetry = .init()
    public var overlayConfig: MonitorOverlayConfig = .init()

    public var liveFrameImage: UIImage?
    public var isCameraFramePortrait: Bool = false
    public var afFrames: [CameraAFFrame] = []
    public var primaryAFStatus: CameraAFStatus = .inactive
    public var rgbHistogram: MonitorRGBHistogram = .empty

    public var storageItems: [CameraStorageItem] = []
    public var storageThumbnails: [String: UIImage] = [:]
    public var isLoadingStorage: Bool = false
    public var downloadingItemID: String?
    public var statusToast: String?
    public var isTriggeringAction: Bool = false
    public var awaitingWiFiReturnForPTPIP: Bool = false
    public var currentWiFiIP: String? = nil

    public var isOnCameraWiFi: Bool {
        currentWiFiIP?.hasPrefix("192.168.1.") == true
    }

    public let bluetoothClient = CanonBluetoothRemoteClient()

    @ObservationIgnored private let ccapiClient = CanonCCAPIClient()
    @ObservationIgnored private let ptpipClient = CanonPTPIPClient()
    @ObservationIgnored private let processor = MonitorImageProcessor()
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var isLiveRenderInFlight = false
    @ObservationIgnored private var liveRenderedFrames = 0
    @ObservationIgnored private var liveFPSMark = ContinuousClock.now
    @ObservationIgnored private var settingsPollTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    public init() {
        let savedModeRaw = UserDefaults.standard.string(forKey: Self.savedModeKey) ?? CameraMonitorTransportMode.bluetooth.rawValue
        let mode = CameraMonitorTransportMode(rawValue: savedModeRaw) ?? .bluetooth
        self.transportMode = mode
        self.hostAddress = UserDefaults.standard.string(forKey: Self.savedHostKey) ?? "192.168.1.2"
        let storedPort = UserDefaults.standard.integer(forKey: Self.savedPortKey)
        self.portNumber = storedPort > 0 ? storedPort : mode.defaultPort
        if UserDefaults.standard.object(forKey: Self.savedPreferHTTPSKey) == nil {
            self.preferHTTPS = true
        } else {
            self.preferHTTPS = UserDefaults.standard.bool(forKey: Self.savedPreferHTTPSKey)
        }
        self.authUsername = UserDefaults.standard.string(forKey: Self.savedAuthUserKey) ?? ""
        let savedQualityRaw = UserDefaults.standard.string(forKey: Self.savedLiveViewQualityKey) ?? CameraLiveViewQuality.smooth.rawValue
        self.liveViewQuality = CameraLiveViewQuality(rawValue: savedQualityRaw) ?? .smooth

        self.bluetoothClient.onConnectionStateChange = { [weak self] state in
            guard let self, self.transportMode == .bluetooth else { return }
            self.connectionState = state
        }
        self.bluetoothClient.onStatusToast = { [weak self] message in
            self?.showToast(message)
        }
        self.bluetoothClient.onWiFiCredentialsReady = { [weak self] ssid, _ in
            self?.showToast("已读取相机热点 \(ssid)，密码已自动复制")
        }
    }

    public func applyPreset(_ preset: CameraMonitorPresetProfile) {
        transportMode = preset.mode
        hostAddress = preset.host
        portNumber = preset.port
        if preset.mode == .ccapi {
            preferHTTPS = (preset.port == 443)
        }
        persistEndpointPreferences()
    }

    public func persistEndpointPreferences() {
        UserDefaults.standard.set(transportMode.rawValue, forKey: Self.savedModeKey)
        UserDefaults.standard.set(hostAddress, forKey: Self.savedHostKey)
        UserDefaults.standard.set(portNumber, forKey: Self.savedPortKey)
        UserDefaults.standard.set(preferHTTPS, forKey: Self.savedPreferHTTPSKey)
        UserDefaults.standard.set(authUsername, forKey: Self.savedAuthUserKey)
        UserDefaults.standard.set(liveViewQuality.rawValue, forKey: Self.savedLiveViewQualityKey)
    }

    /// Live-switches between smooth (low-res high-FPS) and high-quality (higher detail, lower FPS) preview.
    public func setLiveViewQuality(_ quality: CameraLiveViewQuality) {
        guard liveViewQuality != quality || !connectionState.isConnected else { return }
        liveViewQuality = quality
        UserDefaults.standard.set(quality.rawValue, forKey: Self.savedLiveViewQualityKey)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        guard connectionState.isConnected else { return }
        let mode = transportMode
        Task { [weak self] in
            guard let self else { return }
            switch mode {
            case .ptpip:
                let accepted = await self.ptpipClient.setLiveViewQuality(quality) { [weak self] msg in
                    Task { @MainActor [weak self] in
                        self?.bluetoothClient.appendLog(msg)
                    }
                }
                if quality == .smooth && !accepted {
                    self.showToast("已切换流畅预览（极速降采样高帧 · 机身不支持小图流）")
                } else {
                    self.showToast(quality == .smooth ? "已切换流畅预览（相机小图流 · 低清高帧）" : "已切换高清预览（全分辨率细节）")
                }
            case .ccapi:
                do {
                    try await self.ccapiClient.startLiveView(size: quality == .smooth ? "small" : "medium")
                    self.showToast(quality == .smooth ? "已切换流畅预览（small）" : "已切换高清预览（medium）")
                } catch {
                    self.showToast("切换画质失败：\(error.localizedDescription)")
                }
            case .mock:
                self.showToast(quality == .smooth ? "模拟流畅预览（低清高帧）" : "模拟高清预览（细节优先）")
            case .bluetooth, .uvcExternal:
                break
            }
        }
    }

    public func refreshWiFiStatus() {
        currentWiFiIP = CanonPTPIPClient.currentWiFiIPv4Address()
    }

    /// One-tap entry for Bluetooth remote (shutter / REC / AF only, no Wi-Fi required).
    public func startBluetoothRemoteMode() {
        transportMode = .bluetooth
        persistEndpointPreferences()
        connect()
    }

    /// One-tap entry for Wi-Fi LiveView monitoring (PTP/IP / EOS Utility).
    /// Reminds the user if the phone has not joined the camera's Wi-Fi hotspot yet.
    public func startWiFiMonitorMode() {
        refreshWiFiStatus()
        guard currentWiFiIP != nil else {
            connectionState = .error("请先在手机控制中心连接相机 Wi-Fi 热点（EOS Utility 模式），再点击连接。")
            showToast("请先连接相机 Wi-Fi 才能使用实时监看")
            return
        }
        if !isOnCameraWiFi {
            showToast("提醒：使用 Wi-Fi 监看前请确认已连入相机 Wi-Fi 热点")
        }
        connectPTPIPAfterWiFiJoin(host: hostAddress.isEmpty ? "192.168.1.2" : hostAddress, port: 15740)
    }

    /// Called automatically when entering Monitor: refreshes Wi-Fi status and auto-connects
    /// PTP/IP if already on Canon camera Wi-Fi (192.168.1.x), otherwise lets user choose Bluetooth vs Wi-Fi.
    public func startAutoConnectIfPossible() {
        refreshWiFiStatus()
        guard !connectionState.isConnected, !connectionState.isConnecting else { return }
        if isOnCameraWiFi {
            showToast("检测到已连入相机 Wi-Fi，自动启动实时监看…")
            connectPTPIPAfterWiFiJoin(host: "192.168.1.2", port: 15740)
            return
        }
        if transportMode == .bluetooth && bluetoothClient.hasSavedDevice {
            bluetoothClient.autoReconnectOnAppear()
        }
    }

    public func markOpeningWiFiSettings() {
        awaitingWiFiReturnForPTPIP = true
        if !bluetoothClient.wifiPassword.isEmpty {
            bluetoothClient.copyWiFiPassword()
        }
    }

    public func handleAppBecameActive() {
        refreshWiFiStatus()
        if awaitingWiFiReturnForPTPIP {
            awaitingWiFiReturnForPTPIP = false
            showToast("已返回微影，正在等待 Wi-Fi 路由并建立 PTP/IP 取景…")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                self?.connectPTPIPAfterWiFiJoin()
            }
            return
        }
        let isSpinningBLE = (transportMode == .bluetooth && connectionState.isConnecting)
        if (!connectionState.isConnected && !connectionState.isConnecting) || isSpinningBLE {
            if isOnCameraWiFi {
                bluetoothClient.stopScanning()
                showToast("检测到相机 Wi-Fi，正在直连实时监看…")
                connectPTPIPAfterWiFiJoin(host: "192.168.1.2", port: 15740)
            }
        }
    }

    public func connect() {
        let shouldDisconnectBLE = (transportMode != .ptpip)
        disconnect(resetState: false, disconnectBluetooth: shouldDisconnectBLE)
        persistEndpointPreferences()

        if transportMode == .bluetooth {
            if !bluetoothClient.reconnectLastDeviceIfPossible() {
                bluetoothClient.startScanning()
                connectionState = .connecting("正在扫描附近的佳能蓝牙相机…")
            }
            return
        }

        if transportMode == .uvcExternal {
            connectionState = .error(CanonMonitorServiceError.uvcUnavailableOnIPhone.localizedDescription)
            return
        }

        if transportMode == .mock {
            startMockMonitor()
            return
        }

        let targetHost = hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPort = portNumber > 0 ? portNumber : transportMode.defaultPort
        guard !targetHost.isEmpty else {
            connectionState = .error("请输入相机屏幕显示的 CCAPI URL 或 Wi-Fi IP 地址")
            return
        }

        let selectedMode = transportMode
        let useHTTPS = preferHTTPS
        let user = authUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = authPassword
        connectionState = .connecting("正在连接 \(selectedMode.title) (\(targetHost))…")

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                switch selectedMode {
                case .ccapi:
                    await self.ccapiClient.setCredentials(username: user, password: pass)
                    let result = try await self.ccapiClient.probeDevice(
                        rawHostOrURL: targetHost,
                        port: targetPort,
                        preferHTTPS: useHTTPS
                    )
                    try Task.checkCancellation()
                    self.connectionState = .connected(result.info)

                    if let initialSettings = try? await self.ccapiClient.fetchShootingSettings() {
                        self.telemetry = initialSettings
                    }
                    self.startSettingsPolling()

                    do {
                        let ccapiSize = self.liveViewQuality == .smooth ? "small" : "medium"
                        try await self.ccapiClient.startLiveView(size: ccapiSize)
                        self.showToast("已连接 \(result.info.productName) (\(result.endpoint.scheme.uppercased()):\(result.endpoint.port))")
                    } catch {
                        // Camera may still be on the Wi-Fi menu screen; keep connected and retry liveview smoothly.
                        self.showToast("已连上 \(result.info.productName)，请轻按快门退出机身菜单开启实时取景")
                    }
                    await self.runCCAPILiveViewLoop()

                case .ptpip:
                    let info = try await self.ptpipClient.connect(
                        host: targetHost,
                        port: targetPort,
                        quality: self.liveViewQuality
                    ) { [weak self] msg in
                        Task { @MainActor [weak self] in
                            self?.bluetoothClient.appendLog(msg)
                        }
                    }
                    try Task.checkCancellation()
                    self.connectionState = .connected(info)
                    self.telemetry = CameraExposureTelemetry(
                        iso: "AUTO",
                        shutterSpeed: "1/125",
                        aperture: "f/2.8",
                        whiteBalance: "AWB",
                        shootingMode: "PTP/IP"
                    )
                    self.showToast("已通过 PTP/IP 连接 \(info.productName)")
                    await self.runPTPIPLiveViewLoop()

                case .bluetooth, .mock, .uvcExternal:
                    break
                }
            } catch is CancellationError {
                return
            } catch {
                self.connectionState = .error(error.localizedDescription)
            }
        }
    }

    public func startBluetoothScan() {
        transportMode = .bluetooth
        persistEndpointPreferences()
        bluetoothClient.startScanning()
    }

    public func stopBluetoothScan() {
        bluetoothClient.stopScanning()
    }

    public func connectBluetoothDevice(_ device: DiscoveredCanonBLEDevice) {
        disconnect(resetState: false)
        transportMode = .bluetooth
        persistEndpointPreferences()
        bluetoothClient.connect(deviceID: device.id)
    }

    public func wakeUpCameraWiFiAndCopyPassword() {
        bluetoothClient.wakeUpCameraWiFiAP()
    }

    public func copyCameraWiFiPassword() {
        bluetoothClient.copyWiFiPassword()
    }

    public func connectPTPIPAfterWiFiJoin(host: String? = nil, port: Int = 15740) {
        bluetoothClient.stopScanning()
        transportMode = .ptpip
        hostAddress = host ?? bluetoothClient.discoveredCameraIP
        portNumber = port
        persistEndpointPreferences()
        connect()
    }

    public func disconnect(resetState: Bool = true, disconnectBluetooth: Bool = true) {
        streamTask?.cancel()
        streamTask = nil
        renderTask?.cancel()
        renderTask = nil
        isLiveRenderInFlight = false
        settingsPollTask?.cancel()
        settingsPollTask = nil
        if disconnectBluetooth {
            bluetoothClient.disconnect()
        }

        let mode = transportMode
        let ccapi = ccapiClient
        let ptpip = ptpipClient

        Task.detached(priority: .utility) {
            if mode == .ccapi {
                await ccapi.stopLiveView()
            } else if mode == .ptpip {
                await ptpip.disconnect()
            }
        }

        if resetState {
            connectionState = .disconnected
            liveFrameImage = nil
            isCameraFramePortrait = false
            lastFrameKB = 0
            latestLVDiagnostic = ""
            latestAFSnapshot = ""
            afFrames = []
            primaryAFStatus = .inactive
            rgbHistogram = .empty
            telemetry.liveFPS = 0
            telemetry.isRecording = false
        }
    }

    // MARK: - Live View Loops

    private func startMockMonitor() {
        let mockInfo = CameraDeviceInfo(
            productName: "Canon EOS R6 V (模拟信号)",
            firmwareVersion: "C-Log3 10-bit",
            serialNumber: "MOCK-R6V",
            ipAddress: "local",
            transportMode: .mock,
            batteryLevel: "92%",
            supportedAPIVersions: ["Mock"]
        )
        connectionState = .connected(mockInfo)
        telemetry = CameraExposureTelemetry(
            iso: "800",
            shutterSpeed: "1/100",
            aperture: "f/2.8",
            exposureCompensation: "0.0",
            whiteBalance: "5600K",
            shootingMode: "M · C-Log3",
            isRecording: false,
            liveFPS: 24,
            availableISOs: ["100", "200", "400", "800", "1600", "3200", "6400"],
            availableShutters: ["1/50", "1/100", "1/125", "1/250", "1/500", "1/1000"],
            availableApertures: ["f/1.4", "f/2.0", "f/2.8", "f/4.0", "f/5.6", "f/8.0"],
            availableWBs: ["AWB", "3200K", "4500K", "5600K", "6500K"]
        )
        showToast("已接入模拟 C-Log3 监看信号")

        streamTask = Task { [weak self] in
            var phase = 0.0
            while !Task.isCancelled {
                guard let self else { return }
                let config = self.overlayConfig
                let isRec = self.telemetry.isRecording
                let rendered = await self.processor.renderMockFrame(
                    phase: phase,
                    isRecording: isRec,
                    config: config
                )

                guard !Task.isCancelled else { return }
                if let img = rendered.image {
                    self.liveFrameImage = img
                    self.isCameraFramePortrait = img.size.height > img.size.width
                }
                let mockLocked = Int(phase * 0.5) % 2 == 1
                let mockStatus: CameraAFStatus = mockLocked ? .locked : .tracking
                let mockCX = 0.30 + 0.40 * (0.5 + 0.5 * sin(phase * 0.6))
                self.afFrames = [CameraAFFrame(
                    normalizedRect: CGRect(x: max(0.05, mockCX - 0.08), y: 0.24, width: 0.16, height: 0.22),
                    status: mockStatus,
                    isPrimary: true
                )]
                self.primaryAFStatus = mockStatus
                self.rgbHistogram = rendered.histogram
                self.telemetry.liveFPS = 24.0
                phase += 0.08
                try? await Task.sleep(for: .milliseconds(42))
            }
        }
    }

    private func runCCAPILiveViewLoop() async {
        var frameCount = 0
        var lastFPSMark = ContinuousClock.now
        var consecutiveErrors = 0

        while !Task.isCancelled {
            do {
                let jpegData = try await ccapiClient.fetchLiveViewFrame()
                consecutiveErrors = 0
                self.lastFrameKB = max(1, jpegData.count / 1024)
                let config = overlayConfig
                let rendered = await processor.process(jpegData: jpegData, config: config)
                if !Task.isCancelled, let img = rendered.image {
                    self.liveFrameImage = img
                    self.isCameraFramePortrait = img.size.height > img.size.width
                    self.rgbHistogram = rendered.histogram
                }
                frameCount += 1
                let now = ContinuousClock.now
                let elapsed = lastFPSMark.duration(to: now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                if seconds >= 1.0 {
                    self.telemetry.liveFPS = Double(frameCount) / seconds
                    frameCount = 0
                    lastFPSMark = now
                }
                try? await Task.sleep(for: .milliseconds(self.liveViewQuality == .smooth ? 10 : 25))
            } catch is CancellationError {
                return
            } catch {
                consecutiveErrors += 1
                if consecutiveErrors == 3 || consecutiveErrors == 8 {
                    let ccapiSize = self.liveViewQuality == .smooth ? "small" : "medium"
                    try? await ccapiClient.startLiveView(size: ccapiSize)
                }
                if consecutiveErrors >= 15 {
                    connectionState = .error("实时取景中断：\(error.localizedDescription)")
                    return
                }
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }

    private func runPTPIPLiveViewLoop() async {
        var totalPackets = 0
        var consecutiveWarmupMisses = 0
        var consecutiveSocketErrors = 0
        var loggedInitialLVSegments = false
        var lastLoggedAFStatus: CameraAFStatus = .inactive
        let focusLockHaptic = UIImpactFeedbackGenerator(style: .light)

        self.isLiveRenderInFlight = false
        self.liveRenderedFrames = 0
        self.liveFPSMark = ContinuousClock.now

        // Give the camera ~250ms to finish exiting the Wi-Fi pairing screen before first 0x9153 pull
        try? await Task.sleep(for: .milliseconds(250))

        while !Task.isCancelled {
            let fetchStart = ContinuousClock.now
            do {
                let shouldLogDiag = (consecutiveWarmupMisses == 0 || consecutiveWarmupMisses == 5)
                let packet = try await ptpipClient.fetchLiveViewPacket { [weak self] diag in
                    guard shouldLogDiag else { return }
                    Task { @MainActor [weak self] in
                        self?.bluetoothClient.appendLog(diag)
                    }
                }
                consecutiveWarmupMisses = 0
                consecutiveSocketErrors = 0
                totalPackets += 1

                // Update AF overlay & focus-lock haptic immediately without waiting for image render
                self.afFrames = packet.afFrames
                let nextAFStatus = packet.afFrames.first?.status ?? .inactive
                if nextAFStatus == .locked && self.primaryAFStatus != .locked {
                    focusLockHaptic.impactOccurred()
                }
                self.primaryAFStatus = nextAFStatus
                if let afSnap = packet.afActivitySnapshot, afSnap != self.latestAFSnapshot {
                    self.latestAFSnapshot = afSnap
                    print("[VeyoAF] \(afSnap)")
                    self.bluetoothClient.appendLog(afSnap)
                }
                if let summary = packet.diagnosticSummary {
                    if !loggedInitialLVSegments || nextAFStatus != lastLoggedAFStatus || totalPackets % 45 == 0 {
                        self.latestLVDiagnostic = summary
                    }
                    if !loggedInitialLVSegments || nextAFStatus != lastLoggedAFStatus {
                        print("[VeyoLV] \(summary)")
                        self.bluetoothClient.appendLog(summary)
                    }
                    loggedInitialLVSegments = true
                    lastLoggedAFStatus = nextAFStatus
                }

                self.lastFrameKB = max(1, packet.jpegData.count / 1024)

                // Overlap network fetch with GPU/ImageIO rendering (drop stale frame if render is busy)
                if !self.isLiveRenderInFlight {
                    self.isLiveRenderInFlight = true
                    let config = overlayConfig
                    let updateHistogram = (totalPackets % 4 == 1)
                    let jpegData = packet.jpegData
                    renderTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        let rendered = await self.processor.process(
                            jpegData: jpegData,
                            config: config,
                            computeHistogram: updateHistogram,
                            fastDownsample: false
                        )
                        self.isLiveRenderInFlight = false
                        guard !Task.isCancelled, let img = rendered.image else { return }
                        self.liveFrameImage = img
                        self.isCameraFramePortrait = img.size.height > img.size.width
                        if !config.showHistogram {
                            self.rgbHistogram = .empty
                        } else if !rendered.histogram.isEmpty {
                            self.rgbHistogram = rendered.histogram
                        }
                        self.liveRenderedFrames += 1
                        let now = ContinuousClock.now
                        let elapsed = self.liveFPSMark.duration(to: now)
                        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                        if seconds >= 1.0 {
                            self.telemetry.liveFPS = Double(self.liveRenderedFrames) / seconds
                            self.liveRenderedFrames = 0
                            self.liveFPSMark = now
                        }
                    }
                }

                if totalPackets % 30 == 0 {
                    await ptpipClient.pollCameraEvents()
                }

                // Adaptive pacing: zero sleep if network took >=12ms, tiny 4ms breath only on ultra-fast replies
                let fetchDuration = fetchStart.duration(to: .now)
                let fetchMs = Double(fetchDuration.components.seconds) * 1000.0 + Double(fetchDuration.components.attoseconds) / 1e15
                if fetchMs < 12.0 {
                    try? await Task.sleep(for: .milliseconds(4))
                } else {
                    await Task.yield()
                }
            } catch is CancellationError {
                renderTask?.cancel()
                renderTask = nil
                self.isLiveRenderInFlight = false
                return
            } catch CanonMonitorServiceError.liveViewUnavailable {
                consecutiveWarmupMisses += 1
                if consecutiveWarmupMisses == 3 || consecutiveWarmupMisses == 10 || consecutiveWarmupMisses % 20 == 0 {
                    await ptpipClient.enableLiveViewOutput()
                } else {
                    await ptpipClient.pollCameraEvents()
                }
                try? await Task.sleep(for: .milliseconds(200))
            } catch {
                consecutiveSocketErrors += 1
                if consecutiveSocketErrors >= 4 {
                    renderTask?.cancel()
                    renderTask = nil
                    self.isLiveRenderInFlight = false
                    connectionState = .error("PTP/IP 取景中断：\(error.localizedDescription)")
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func startSettingsPolling() {
        settingsPollTask?.cancel()
        settingsPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, !Task.isCancelled else { return }
                if let latest = try? await self.ccapiClient.fetchShootingSettings() {
                    let keepFPS = self.telemetry.liveFPS
                    let keepRec = self.telemetry.isRecording
                    var merged = latest
                    merged.liveFPS = keepFPS
                    merged.isRecording = keepRec
                    self.telemetry = merged
                }
            }
        }
    }

    // MARK: - Camera Remote Controls

    public func updateParameter(key: String, value: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if transportMode == .mock {
            switch key {
            case "iso": telemetry.iso = value
            case "tv": telemetry.shutterSpeed = value
            case "av": telemetry.aperture = value
            case "wb": telemetry.whiteBalance = value
            default: break
            }
            showToast("已设置 \(key.uppercased()) = \(value)")
            return
        }

        guard transportMode == .ccapi, connectionState.isConnected else {
            showToast("当前连接模式暂不支持远程修改该参数")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let rawValue = (key == "av" && value.hasPrefix("f/")) ? String(value.dropFirst(2)) : value
                try await self.ccapiClient.updateSetting(settingKey: key, value: rawValue)
                if let refreshed = try? await self.ccapiClient.fetchShootingSettings() {
                    let fps = self.telemetry.liveFPS
                    let rec = self.telemetry.isRecording
                    var next = refreshed
                    next.liveFPS = fps
                    next.isRecording = rec
                    self.telemetry = next
                }
            } catch {
                self.showToast(error.localizedDescription)
            }
        }
    }

    public func triggerShutter() {
        guard connectionState.isConnected, !isTriggeringAction else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if transportMode == .bluetooth {
            bluetoothClient.sendShutter(delay2s: false)
            return
        }
        if transportMode == .mock {
            showToast("模拟快门已触发")
            return
        }
        isTriggeringAction = true
        let mode = transportMode
        Task { [weak self] in
            guard let self else { return }
            defer { self.isTriggeringAction = false }
            do {
                if mode == .ccapi {
                    try await self.ccapiClient.triggerShutter()
                } else if mode == .ptpip {
                    try await self.ptpipClient.triggerShutter()
                }
                self.showToast("已触发相机快门")
            } catch {
                self.showToast(error.localizedDescription)
            }
        }
    }

    public func triggerBluetooth2sShutter() {
        guard transportMode == .bluetooth, connectionState.isConnected else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        bluetoothClient.sendShutter(delay2s: true)
    }

    public func triggerBluetoothAF() {
        guard transportMode == .bluetooth, connectionState.isConnected else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        bluetoothClient.sendAutofocus()
    }

    public func triggerBluetoothZoom(tele: Bool) {
        guard transportMode == .bluetooth, connectionState.isConnected else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        bluetoothClient.sendZoom(tele: tele)
    }

    public func toggleRecord() {
        guard connectionState.isConnected else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let nextState = !telemetry.isRecording
        if transportMode == .bluetooth {
            bluetoothClient.sendMovieRecordToggle()
            telemetry.isRecording = nextState
            showToast(nextState ? "蓝牙已发送开始录像指令" : "蓝牙已发送停止录像指令")
            return
        }
        if transportMode == .mock {
            telemetry.isRecording = nextState
            showToast(nextState ? "模拟录像已开始" : "模拟录像已停止")
            return
        }
        guard transportMode == .ccapi else {
            showToast("当前协议请在机身端按录像键")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ccapiClient.toggleMovieRecord(start: nextState)
                self.telemetry.isRecording = nextState
                self.showToast(nextState ? "相机已开始录像" : "相机已停止录像")
            } catch {
                self.showToast(error.localizedDescription)
            }
        }
    }

    // MARK: - In-Camera SD Card Media Browser & Direct Import

    public func refreshStorageContents() {
        if transportMode == .mock {
            let mockPrefix = "http" + "://localhost/mock/"
            storageItems = [
                CameraStorageItem(
                    id: "mock-1",
                    filename: "R6V_0042.CR3",
                    directory: "100CANON",
                    fileSizeBytes: 28_400_000,
                    assetType: .photo,
                    isRAW: true,
                    thumbnailURL: nil,
                    downloadURL: URL(string: "\(mockPrefix)R6V_0042.CR3")!
                ),
                CameraStorageItem(
                    id: "mock-2",
                    filename: "R6V_0043_CLog3.MP4",
                    directory: "100CANON",
                    fileSizeBytes: 185_000_000,
                    assetType: .video,
                    isRAW: false,
                    thumbnailURL: nil,
                    downloadURL: URL(string: "\(mockPrefix)R6V_0043_CLog3.MP4")!
                )
            ]
            return
        }

        guard transportMode == .ccapi, connectionState.isConnected else {
            storageItems = []
            return
        }

        isLoadingStorage = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingStorage = false }
            do {
                let items = try await self.ccapiClient.listContents()
                self.storageItems = items
                for item in items.prefix(24) {
                    if let thumbURL = item.thumbnailURL,
                       let data = await self.ccapiClient.fetchThumbnailData(url: thumbURL),
                       let img = UIImage(data: data) {
                        self.storageThumbnails[item.id] = img
                    }
                }
            } catch {
                self.showToast("读取机内卡槽失败：\(error.localizedDescription)")
            }
        }
    }

    public func downloadAndImport(item: CameraStorageItem, into viewModel: DarkroomViewModel) async -> Bool {
        if transportMode == .mock {
            showToast("模拟模式仅演示卡槽列表，连接真机后可直传原片到相册")
            return false
        }
        guard downloadingItemID == nil else { return false }
        downloadingItemID = item.id
        defer { downloadingItemID = nil }

        do {
            let localURL = try await ccapiClient.downloadFile(from: item.downloadURL, filename: item.filename)
            if viewModel.activeProject == nil {
                let mode: ProjectWorkflowMode = item.assetType == .video ? .video : .photo
                let name = "Canon 机内导入"
                if let existing = viewModel.projects.first(where: { $0.name == name }) {
                    viewModel.openProject(existing)
                } else {
                    viewModel.createAndOpenProject(name: name, workflowMode: mode)
                }
            }
            viewModel.importFromFilePicker(urls: [localURL])
            showToast("已导入 \(item.filename) 到相册")
            return true
        } catch {
            showToast("下载失败：\(error.localizedDescription)")
            return false
        }
    }

    public func showToast(_ text: String) {
        toastTask?.cancel()
        statusToast = text
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }
}
