@preconcurrency import CoreBluetooth
@preconcurrency import CoreLocation
import Foundation
import Observation
import UIKit
import VeyoMobileCore

public struct DJIDiscoveredPeripheral: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let model: DJICameraModel
    public let rssi: Int
    public let isPreviouslyPaired: Bool
}

/// CoreBluetooth + CoreLocation controller for DJI Osmo Action 5 Pro (R-SDK `0xAA` over GATT `FFF0` / `FFF4` / `FFF5`).
@Observable
@MainActor
public final class DJIBluetoothService: NSObject {
    public var bluetoothState: CBManagerState = .unknown
    public var isScanning: Bool = false
    public var isPassiveProximityWatchActive: Bool = false
    public var discoveredDevices: [DJIDiscoveredPeripheral] = []
    public var proximityDetectedDevice: DJIDiscoveredPeripheral?
    public var pairingState: DJIPairingState = .disconnected
    public var connectedDeviceName: String?
    public var connectedModel: DJICameraModel = .osmoAction5Pro
    public var telemetry: DJILiveCameraTelemetry = DJILiveCameraTelemetry()
    public var logs: [String] = []

    // Live GPS push state
    public var isGPSStreamingEnabled: Bool = false
    public var locationAuthStatus: CLAuthorizationStatus = .notDetermined
    public var lastGPSCoordinateText: String?
    public var lastGPSSpeedKmh: Double?
    public var gpsPushCount: Int = 0

    // Session highlight tags recorded from phone while camera is recording
    public var sessionHighlightTimestamps: [Double] = []

    private var centralManager: CBCentralManager?
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var parser = DJIRSDKStreamParser()
    private var nextSequence: UInt16 = 1
    private var cameraDeviceID: UInt32 = 0x0000FF44
    private var proximityDismissedUntilByID: [UUID: Date] = [:]
    private var shouldStartPassiveWatchOnPowerOn: Bool = false

    private var locationManager: CLLocationManager?
    private var lastGPSPushDate: Date = .distantPast

    private static let pairedIDsKey = "veyo.dji.pairedPeripheralIDs"
    nonisolated private static var serviceCBUUID: CBUUID { CBUUID(string: DJIBLEConstants.serviceUUID) }
    nonisolated private static var notifyCBUUID: CBUUID { CBUUID(string: DJIBLEConstants.notifyCharacteristicUUID) }
    nonisolated private static var writeCBUUID: CBUUID { CBUUID(string: DJIBLEConstants.writeCharacteristicUUID) }

    public override init() {
        super.init()
    }

    public var isPaired: Bool {
        if case .paired = pairingState { return true }
        return false
    }

    public var isConnecting: Bool {
        switch pairingState {
        case .connecting, .awaitingCameraConfirmation:
            return true
        default:
            return false
        }
    }

    public var pairedPeripheralIDs: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.pairedIDsKey) ?? [])
    }

    private func markPeripheralPaired(_ id: UUID) {
        var ids = pairedPeripheralIDs
        ids.insert(id.uuidString)
        UserDefaults.standard.set(Array(ids), forKey: Self.pairedIDsKey)
    }

    public func ensureInitialized() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: nil)
        }
        if locationManager == nil {
            let lm = CLLocationManager()
            lm.delegate = self
            lm.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            lm.distanceFilter = kCLDistanceFilterNone
            locationManager = lm
            locationAuthStatus = lm.authorizationStatus
        }
    }

    /// Starts low-power passive BLE proximity watch if the user has previously paired a DJI Action camera.
    /// When the paired camera powers on nearby, `proximityDetectedDevice` is populated to trigger the AirPods-style popup.
    public func startPassiveProximityWatch() {
        guard !pairedPeripheralIDs.isEmpty else { return }
        guard pairingState == .disconnected else { return }
        shouldStartPassiveWatchOnPowerOn = true
        ensureInitialized()
        guard let central = centralManager, central.state == .poweredOn else { return }
        guard !isScanning && !isPassiveProximityWatchActive else { return }
        isPassiveProximityWatchActive = true
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func stopPassiveProximityWatch() {
        shouldStartPassiveWatchOnPowerOn = false
        if isPassiveProximityWatchActive {
            centralManager?.stopScan()
            isPassiveProximityWatchActive = false
        }
    }

    public func dismissProximityPopup(cooldownSeconds: TimeInterval = 90) {
        if let dev = proximityDetectedDevice {
            proximityDismissedUntilByID[dev.id] = Date().addingTimeInterval(cooldownSeconds)
        }
        proximityDetectedDevice = nil
    }

    public func connectFromProximityPopup() {
        guard let device = proximityDetectedDevice else { return }
        connect(to: device)
    }

    public func startScan() {
        ensureInitialized()
        guard let central = centralManager else { return }
        guard central.state == .poweredOn else {
            appendLog("蓝牙未开启，请先打开系统蓝牙")
            return
        }
        isPassiveProximityWatchActive = false
        discoveredDevices.removeAll()
        peripheralsByID.removeAll()
        isScanning = true
        appendLog("开始扫描附近的 DJI Osmo Action 相机…")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func stopScan() {
        centralManager?.stopScan()
        isScanning = false
        isPassiveProximityWatchActive = false
    }

    public func connect(to device: DJIDiscoveredPeripheral) {
        guard let central = centralManager, let peripheral = peripheralsByID[device.id] else { return }
        stopScan()
        activePeripheral = peripheral
        peripheral.delegate = self
        connectedDeviceName = device.name
        connectedModel = device.model
        pairingState = .connecting
        parser.reset()
        appendLog("正在连接 \(device.name)…")
        central.connect(peripheral, options: nil)
    }

    public func disconnect() {
        stopGPSStreaming()
        if let peripheral = activePeripheral {
            centralManager?.cancelPeripheralConnection(peripheral)
        }
        cleanupConnectionState(reason: "已手动断开连接")
    }

    // MARK: - Camera Controls (DJI R-SDK)

    public func toggleRecording() {
        guard isPaired else { return }
        let shouldStart = !telemetry.status.isRecording
        if shouldStart {
            sessionHighlightTimestamps.removeAll()
        }
        let seq = consumeSequence()
        let frame = DJIRSDKCodec.buildRecordControl(deviceID: cameraDeviceID, start: shouldStart, seq: seq)
        sendRSDKFrame(frame, label: shouldStart ? "开始录制 (0x1D/0x03)" : "停止录制 (0x1D/0x03)")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public func triggerShutter() {
        guard isPaired else { return }
        let seq = consumeSequence()
        let frame = DJIRSDKCodec.buildRecordControl(deviceID: cameraDeviceID, start: true, seq: seq)
        sendRSDKFrame(frame, label: "拍照快门 (0x1D/0x03)")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public func switchMode(_ mode: DJICameraMode) {
        guard isPaired else { return }
        let seq = consumeSequence()
        let frame = DJIRSDKCodec.buildModeSwitch(deviceID: cameraDeviceID, mode: mode, seq: seq)
        sendRSDKFrame(frame, label: "切换模式 → \(mode.displayName) (0x1D/0x04)")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func markHighlight() {
        guard isPaired else { return }
        let seq = consumeSequence()
        let frame = DJIRSDKCodec.buildKeyReport(keyCode: .highlight, seq: seq)
        sendRSDKFrame(frame, label: "写入 Highlight 标记 (0x00/0x11)")
        let ts = Double(max(0, telemetry.recordTimeSeconds))
        sessionHighlightTimestamps.append(ts)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    public func putToSleep() {
        guard isPaired else { return }
        let seq = consumeSequence()
        let frame = DJIRSDKCodec.buildSleepCommand(seq: seq)
        sendRSDKFrame(frame, label: "请求相机休眠 (0x00/0x1A)")
    }

    /// Sends DUML `SetPairingPIN` (`0x07/0x45`) + `ConnectToWiFi` (`0x07/0x47`) over BLE GATT `FFF5`
    /// to wake the Osmo Action 5 Pro 5.8 GHz SoftAP before joining Wi-Fi 6.
    public func wakeCameraWiFiAP(ssid: String, password: String) {
        guard isPaired else {
            appendLog("BLE 未连接，无法通过蓝牙唤醒相机 Wi-Fi")
            return
        }
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPass = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let pinFrame = DJIDUMLCodec.buildSetPairingPIN(identifier: "veyo", pin: "osmo", seq: consumeSequence())
        sendRSDKFrame(pinFrame, label: "唤醒 Wi-Fi 握手 (DUML 0x07/0x45)")
        if !trimmedSSID.isEmpty && trimmedPass.count >= 8 {
            let wifiFrame = DJIDUMLCodec.buildConnectToWiFi(ssid: trimmedSSID, password: trimmedPass, seq: consumeSequence())
            sendRSDKFrame(wifiFrame, label: "激活相机 Wi-Fi 6 热点 (DUML 0x07/0x47)")
        }
    }

    // MARK: - Live GPS Push (`0x00/0x17`)

    public func setGPSStreaming(enabled: Bool) {
        ensureInitialized()
        if enabled {
            isGPSStreamingEnabled = true
            gpsPushCount = 0
            if locationAuthStatus == .notDetermined {
                locationManager?.requestWhenInUseAuthorization()
            }
            locationManager?.startUpdatingLocation()
            appendLog("已开启 iPhone GPS 实时写入（1 Hz → 0x00/0x17）")
        } else {
            stopGPSStreaming()
        }
    }

    public func stopGPSStreaming() {
        isGPSStreamingEnabled = false
        locationManager?.stopUpdatingLocation()
    }

    // MARK: - Internal Protocol Handling

    private func consumeSequence() -> UInt16 {
        let current = nextSequence
        nextSequence = nextSequence &+ 1
        if nextSequence == 0 { nextSequence = 1 }
        return current
    }

    private func startPairingHandshake() {
        guard let peripheral = activePeripheral else { return }
        let alreadyPaired = pairedPeripheralIDs.contains(peripheral.identifier.uuidString)
        let verifyMode: UInt8 = alreadyPaired ? 0x00 : 0x01
        pairingState = alreadyPaired ? .connecting : .awaitingCameraConfirmation
        let seq = consumeSequence()
        let request = DJIRSDKCodec.buildConnectionRequest(verifyMode: verifyMode, seq: seq)
        sendRSDKFrame(
            request,
            label: alreadyPaired ? "发送免密重连握手 (0x00/0x19, mode=0)" : "发送首次配对请求 (0x00/0x19, mode=1)"
        )
    }

    private func sendRSDKFrame(_ frameData: Data, label: String) {
        guard let peripheral = activePeripheral, let writeChar = writeCharacteristic else {
            appendLog("发送失败（未就绪）：\(label)")
            return
        }
        let chunks = DJIRSDKCodec.chunkForBLE(frameData)
        let writeType: CBCharacteristicWriteType = writeChar.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse
        for chunk in chunks {
            peripheral.writeValue(chunk, for: writeChar, type: writeType)
        }
        appendLog("→ \(label) (\(frameData.count)B)")
    }

    private func handleIncomingFrame(_ frame: DJIRSDKFrame) {
        switch (frame.cmdSet, frame.cmdID) {
        case (0x00, 0x19):
            handleConnectionFrame(frame)
        case (0x1D, 0x02):
            if let updated = DJIRSDKCodec.parseStatusPush(payload: frame.payload, existing: telemetry) {
                telemetry = updated
            }
        case (0x1D, 0x06):
            if let detail = DJIRSDKCodec.parseModeDetailText(payload: frame.payload) {
                telemetry.modeDetailText = detail
            }
        default:
            break
        }
    }

    private func handleConnectionFrame(_ frame: DJIRSDKFrame) {
        if frame.isResponse {
            guard !frame.payload.isEmpty else { return }
            let retCode = frame.payload[frame.payload.startIndex]
            if retCode == 0 {
                if frame.payload.count >= 5 {
                    let b = frame.payload.startIndex + 1
                    cameraDeviceID = UInt32(frame.payload[b])
                        | (UInt32(frame.payload[b + 1]) << 8)
                        | (UInt32(frame.payload[b + 2]) << 16)
                        | (UInt32(frame.payload[b + 3]) << 24)
                }
                appendLog("← 相机接受握手，deviceID=0x\(String(cameraDeviceID, radix: 16).uppercased())")
                if let pid = activePeripheral?.identifier, pairedPeripheralIDs.contains(pid.uuidString) {
                    finalizePairedSession()
                }
            } else {
                pairingState = .failed("握手返回错误码 \(retCode)")
                appendLog("← 握手失败 ret=\(retCode)")
            }
        } else {
            let reply = DJIRSDKCodec.buildConnectionResponse(returnCode: 0x00, seq: frame.sequence)
            sendRSDKFrame(reply, label: "确认相机配对应答 (0x00/0x19)")
            let allowByte: UInt8 = frame.payload.count >= 28 ? frame.payload[frame.payload.startIndex + 27] : 0
            if allowByte == 1 {
                pairingState = .rejected
                appendLog("← 相机端拒绝了配对请求")
            } else {
                finalizePairedSession()
            }
        }
    }

    private func finalizePairedSession() {
        if let id = activePeripheral?.identifier {
            markPeripheralPaired(id)
        }
        pairingState = .paired(cameraDeviceID: cameraDeviceID)
        appendLog("已建立 DJI R-SDK 会话，订阅实时状态推送")
        let subFrame = DJIRSDKCodec.buildStatusSubscribe(seq: consumeSequence())
        sendRSDKFrame(subFrame, label: "订阅相机状态推送 (0x1D/0x05)")
        let verFrame = DJIRSDKCodec.buildVersionQuery(seq: consumeSequence())
        sendRSDKFrame(verFrame, label: "查询固件版本 (0x00/0x00)")
    }

    private func cleanupConnectionState(reason: String) {
        activePeripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        parser.reset()
        pairingState = .disconnected
        appendLog(reason)
        if !pairedPeripheralIDs.isEmpty {
            startPassiveProximityWatch()
        }
    }

    public func appendLog(_ message: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.append("[\(f.string(from: Date()))] \(message)")
        if logs.count > 80 {
            logs.removeFirst(logs.count - 80)
        }
    }

    nonisolated private static func isLikelyDJIPeripheral(name: String?, advertisedServices: [CBUUID]) -> Bool {
        if advertisedServices.contains(serviceCBUUID) { return true }
        guard let lower = name?.lowercased(), !lower.isEmpty else { return false }
        return lower.contains("osmo")
            || lower.contains("action")
            || lower.contains("dji")
            || lower.contains("pocket")
    }
}

// MARK: - CBCentralManagerDelegate

extension DJIBluetoothService: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.bluetoothState = state
            if state == .poweredOn && self.shouldStartPassiveWatchOnPowerOn {
                self.startPassiveProximityWatch()
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard Self.isLikelyDJIPeripheral(name: advName, advertisedServices: services) else { return }

        let id = peripheral.identifier
        let name = advName ?? "DJI Osmo Camera"
        let rssiVal = RSSI.intValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.peripheralsByID[id] = peripheral
            let isPreviouslyPaired = self.pairedPeripheralIDs.contains(id.uuidString)
            let item = DJIDiscoveredPeripheral(
                id: id,
                name: name,
                model: DJICameraModel.infer(fromAdvertisedName: name),
                rssi: rssiVal,
                isPreviouslyPaired: isPreviouslyPaired
            )
            if let idx = self.discoveredDevices.firstIndex(where: { $0.id == id }) {
                self.discoveredDevices[idx] = item
            } else {
                self.discoveredDevices.append(item)
                self.appendLog("发现设备：\(name) (\(rssiVal) dBm)")
            }

            // Trigger AirPods-style auto popup when a previously paired Action 5 Pro powers on nearby
            if isPreviouslyPaired,
               self.pairingState == .disconnected,
               self.proximityDetectedDevice == nil,
               rssiVal >= -88,
               rssiVal != 127 {
                let cooldownUntil = self.proximityDismissedUntilByID[id] ?? .distantPast
                if Date() >= cooldownUntil {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self.proximityDetectedDevice = item
                }
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.appendLog("BLE 已连接，正在发现服务 FFF0…")
            peripheral.discoverServices([Self.serviceCBUUID])
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let msg = error?.localizedDescription ?? "未知连接错误"
        Task { @MainActor [weak self] in
            self?.pairingState = .failed(msg)
            self?.appendLog("BLE 连接失败：\(msg)")
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        let detail = error?.localizedDescription ?? "正常断开"
        Task { @MainActor [weak self] in
            self?.cleanupConnectionState(reason: "BLE 已断开：\(detail)")
        }
    }
}

// MARK: - CBPeripheralDelegate

extension DJIBluetoothService: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        let errText = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errText {
                self.pairingState = .failed(errText)
                self.appendLog("发现服务失败：\(errText)")
                return
            }
            guard let service = services.first(where: { $0.uuid == Self.serviceCBUUID }) else {
                self.pairingState = .failed("未找到 DJI FFF0 服务")
                self.appendLog("未找到 FFF0 服务")
                return
            }
            peripheral.discoverCharacteristics([Self.notifyCBUUID, Self.writeCBUUID], for: service)
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let chars = service.characteristics ?? []
        let errText = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errText {
                self.pairingState = .failed(errText)
                self.appendLog("发现特征失败：\(errText)")
                return
            }
            for ch in chars {
                if ch.uuid == Self.notifyCBUUID {
                    self.notifyCharacteristic = ch
                    peripheral.setNotifyValue(true, for: ch)
                } else if ch.uuid == Self.writeCBUUID {
                    self.writeCharacteristic = ch
                }
            }
            if self.writeCharacteristic != nil && self.notifyCharacteristic != nil {
                self.appendLog("已订阅 FFF4 通知并绑定 FFF5 写入通道")
                self.startPairingHandshake()
            } else {
                self.pairingState = .failed("缺少 FFF4/FFF5 特征")
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value, !data.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let frames = self.parser.append(data)
            for frame in frames {
                self.handleIncomingFrame(frame)
            }
        }
    }
}

// MARK: - CLLocationManagerDelegate (Live GPS Push)

extension DJIBluetoothService: CLLocationManagerDelegate {
    nonisolated public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            self?.locationAuthStatus = status
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 100 else { return }
        let lat = loc.coordinate.latitude
        let lon = loc.coordinate.longitude
        let alt = loc.altitude
        let speed = max(0, loc.speed)
        let courseRad = loc.course >= 0 ? (loc.course * .pi / 180.0) : 0
        let vNorth = speed * cos(courseRad)
        let vEast = speed * sin(courseRad)
        let ts = loc.timestamp

        Task { @MainActor [weak self] in
            guard let self, self.isGPSStreamingEnabled else { return }
            self.lastGPSCoordinateText = String(format: "%.5f, %.5f", lat, lon)
            self.lastGPSSpeedKmh = speed * 3.6
            guard self.isPaired else { return }
            let now = Date()
            guard now.timeIntervalSince(self.lastGPSPushDate) >= 0.95 else { return }
            self.lastGPSPushDate = now
            let frame = DJIRSDKCodec.buildGPSDataPush(
                timestamp: ts,
                latitudeDegrees: lat,
                longitudeDegrees: lon,
                altitudeMeters: alt,
                speedNorthMS: vNorth,
                speedEastMS: vEast,
                seq: self.consumeSequence()
            )
            self.sendRSDKFrame(frame, label: "GPS 推送")
            self.gpsPushCount += 1
        }
    }
}
