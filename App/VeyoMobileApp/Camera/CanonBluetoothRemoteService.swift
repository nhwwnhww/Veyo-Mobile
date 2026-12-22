import CoreBluetooth
import Foundation
import Observation
import UIKit
import VeyoMobileCore

public enum CanonBLEProtocolKind: String, Equatable, Sendable {
    case cameraConnect = "camera_connect"
    case brE1 = "br_e1"
    case unknown = "unknown"

    public var badgeText: String {
        switch self {
        case .cameraConnect: "Camera Connect"
        case .brE1: "BR-E1 遥控"
        case .unknown: "蓝牙设备"
        }
    }
}

public struct DiscoveredCanonBLEDevice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let advertisesCanonService: Bool
    public let protocolKind: CanonBLEProtocolKind

    public init(
        id: UUID,
        name: String,
        rssi: Int,
        advertisesCanonService: Bool,
        protocolKind: CanonBLEProtocolKind = .unknown
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.advertisesCanonService = advertisesCanonService
        self.protocolKind = protocolKind
    }
}

/// Dual-protocol Canon BLE client supporting:
/// 1) **Camera Connect mode** (`连接至智能手机` / `连接到 Camera Connect`):
///    - Strict sequential GATT handshake:
///      a. Enable notifications on `00010006-...` (`0xf108`), `00020002-...` (`0xf204`), `00020003-...` (`0xf207`).
///      b. Wait for `didUpdateNotificationStateFor` (which triggers iOS BLE bonding if needed).
///      c. Write `0x01` + deviceName to `00010006-...` (`0xf108`) with response; wait for `0x02` (user OK on camera).
///      d. Sequentially write to `0001000a-...` (`0xf104`), waiting for each `didWriteValueFor` ack:
///         `0x03` + 16B persistent ID -> `0x04` + deviceName -> `0x05 0x01` (iOS).
///      e. Write `0x0A` to `00020002-...` (`0xf204`) -> read SSID (`00020004-...`) & 8-digit Password (`00020006-...`).
///      f. Write `0x01` (finish handshake) to `0001000a-...` (`0xf104`).
///      g. When user taps wake-up: copy password and write `0x01` to `00020002-...` (`0xf204`) to start camera Wi-Fi AP.
/// 2) **BR-E1 Wireless Remote mode** (`连接无线遥控器`):
///    - Service: `00050000-0000-1000-0000-d8492fffa821`
///    - Pairing: `00050002-...` (write `0x03`), Command: `00050003-...` (1-byte bitmask).
@MainActor
@Observable
public final class CanonBluetoothRemoteClient: NSObject {
    // Camera Connect GATT UUIDs
    nonisolated(unsafe) public static let handshakeServiceUUID = CBUUID(string: "00010000-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let handshakeInfoCharUUID = CBUUID(string: "0001000a-0000-1000-0000-d8492fffa821")   // 0xf104
    nonisolated(unsafe) public static let handshakeStartCharUUID = CBUUID(string: "00010006-0000-1000-0000-d8492fffa821")  // 0xf108

    nonisolated(unsafe) public static let wifiServiceUUID = CBUUID(string: "00020000-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let wifiControlCharUUID = CBUUID(string: "00020002-0000-1000-0000-d8492fffa821")     // 0xf204
    nonisolated(unsafe) public static let wifiStatusCharUUID = CBUUID(string: "00020003-0000-1000-0000-d8492fffa821")      // 0xf207
    nonisolated(unsafe) public static let wifiSSIDCharUUID = CBUUID(string: "00020004-0000-1000-0000-d8492fffa821")        // 0xf20a
    nonisolated(unsafe) public static let wifiPasswordCharUUID = CBUUID(string: "00020006-0000-1000-0000-d8492fffa821")    // 0xf20e

    nonisolated(unsafe) public static let coreServiceUUID = CBUUID(string: "00030000-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let coreShootingCharUUID = CBUUID(string: "00030030-0000-1000-0000-d8492fffa821")    // 0xf311

    // Legacy BR-E1 Remote Control GATT UUIDs
    nonisolated(unsafe) public static let canonServiceUUID = CBUUID(string: "00050000-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let pairingCharUUID = CBUUID(string: "00050002-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let commandCharUUID = CBUUID(string: "00050003-0000-1000-0000-d8492fffa821")

    public enum ModeBits: UInt8, Sendable {
        case immediate = 0x0C // 0000 1100
        case delay2s   = 0x04 // 0000 0100
        case movie     = 0x08 // 0000 1000
    }

    public enum ButtonBits: UInt8, Sendable {
        case release = 0x00
        case shutter = 0x80 // 1000 0000
        case focus   = 0x40 // 0100 0000
        case tele    = 0x20 // 0010 0000
        case wide    = 0x10 // 0001 0000
    }

    private enum HandshakePhase: Sendable {
        case idle
        case enablingNotifications
        case awaitingUserConfirmation
        case sendingDeviceInfo
        case waitingForWiFiInfo
        case ready
        case startingWiFiAP
    }

    private struct QueuedWrite {
        let characteristic: CBCharacteristic
        let payload: Data
        let label: String
    }

    public var bluetoothState: CBManagerState = .unknown
    public var isScanning: Bool = false
    public var showAllNamedDevices: Bool = false
    public var discoveredDevices: [DiscoveredCanonBLEDevice] = []
    public var connectedDeviceName: String?
    public var connectedDeviceID: UUID?
    public var activeProtocol: CanonBLEProtocolKind = .unknown
    public var isReadyForCommands: Bool = false
    public var lastStatusMessage: String = "点击扫描以查找附近的佳能相机"
    public var debugLogs: [String] = []

    // Camera Connect Wi-Fi AP handover state
    public var wifiSSID: String = ""
    public var wifiPassword: String = ""
    public var discoveredCameraIP: String = "192.168.1.2"
    public var wifiAPStarted: Bool = false
    public var isStartingWiFiAP: Bool = false
    public var hasPasswordCopied: Bool = false

    public var hasWiFiCredentials: Bool {
        !wifiSSID.isEmpty
    }

    public var hasSavedDevice: Bool {
        UserDefaults.standard.string(forKey: Self.lastPairedUUIDKey) != nil
    }

    public var onConnectionStateChange: ((CameraConnectionState) -> Void)?
    public var onStatusToast: ((String) -> Void)?
    public var onWiFiCredentialsReady: ((String, String) -> Void)?

    @ObservationIgnored private var centralManager: CBCentralManager?
    @ObservationIgnored private var peripheralsByID: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var activePeripheral: CBPeripheral?

    // BR-E1 characteristics
    @ObservationIgnored private var pairingCharacteristic: CBCharacteristic?
    @ObservationIgnored private var commandCharacteristic: CBCharacteristic?

    // Camera Connect characteristics
    @ObservationIgnored private var handshakeStartChar: CBCharacteristic?
    @ObservationIgnored private var handshakeInfoChar: CBCharacteristic?
    @ObservationIgnored private var wifiControlChar: CBCharacteristic?
    @ObservationIgnored private var wifiStatusChar: CBCharacteristic?
    @ObservationIgnored private var wifiSSIDChar: CBCharacteristic?
    @ObservationIgnored private var wifiPasswordChar: CBCharacteristic?
    @ObservationIgnored private var coreShootingChar: CBCharacteristic?

    @ObservationIgnored private var handshakePhase: HandshakePhase = .idle
    @ObservationIgnored private var expectedServiceDiscoveryCount: Int = 0
    @ObservationIgnored private var completedServiceDiscoveryCount: Int = 0
    @ObservationIgnored private var pendingNotifyUUIDs: Set<String> = []
    @ObservationIgnored private var writeQueue: [QueuedWrite] = []
    @ObservationIgnored private var isWritingQueuedItem: Bool = false
    @ObservationIgnored private var pendingScanAfterPowerOn: Bool = false
    @ObservationIgnored private var pendingAutoReconnectAfterPowerOn: Bool = false
    @ObservationIgnored private var fastReconnectFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var movieRecordingFlag: Bool = false

    private static let lastPairedUUIDKey = "veyo.canonBLE.lastDeviceUUID"
    private static let pairedCameraConnectUUIDsKey = "veyo.canonBLE.pairedCameraConnectUUIDs"
    private static let persistentDeviceIDKey = "veyo.canonBLE.persistentDeviceID16"
    private static let deviceNameForCamera = "VeyoMobile"

    public override init() {
        super.init()
    }

    private func isPairedCameraConnect(_ id: UUID) -> Bool {
        let saved = UserDefaults.standard.stringArray(forKey: Self.pairedCameraConnectUUIDsKey) ?? []
        return saved.contains(id.uuidString)
    }

    private func markPairedCameraConnect(_ id: UUID) {
        var saved = UserDefaults.standard.stringArray(forKey: Self.pairedCameraConnectUUIDsKey) ?? []
        if !saved.contains(id.uuidString) {
            saved.append(id.uuidString)
            UserDefaults.standard.set(saved, forKey: Self.pairedCameraConnectUUIDsKey)
        }
    }

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        debugLogs.append(line)
        if debugLogs.count > 24 {
            debugLogs.removeFirst(debugLogs.count - 24)
        }
    }

    public func ensureInitialized() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: .main)
        }
    }

    /// Triggered when opening the Monitor screen: initializes CoreBluetooth (prompting permission if needed)
    /// and automatically reconnects to the last paired camera, or starts scanning if none is saved yet.
    public func autoReconnectOnAppear() {
        if connectedDeviceID != nil || activePeripheral?.state == .connecting {
            return
        }
        ensureInitialized()
        guard let central = centralManager else { return }

        if central.state == .poweredOn {
            if !reconnectLastDeviceIfPossible() {
                startScanning()
            }
        } else {
            pendingAutoReconnectAfterPowerOn = true
            lastStatusMessage = stateDescription(for: central.state)
            if central.state == .unknown || central.state == .resetting {
                onConnectionStateChange?(.connecting("正在初始化蓝牙并准备自动连接…"))
            }
        }
    }

    private func persistentClientDeviceID() -> Data {
        if let saved = UserDefaults.standard.data(forKey: Self.persistentDeviceIDKey), saved.count == 16 {
            return saved
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        UserDefaults.standard.set(data, forKey: Self.persistentDeviceIDKey)
        return data
    }

    public func startScanning() {
        ensureInitialized()
        guard let central = centralManager else { return }

        if central.state != .poweredOn {
            pendingScanAfterPowerOn = true
            lastStatusMessage = stateDescription(for: central.state)
            return
        }

        discoveredDevices.removeAll()
        let alreadyConnected = central.retrieveConnectedPeripherals(
            withServices: [Self.handshakeServiceUUID, Self.wifiServiceUUID, Self.canonServiceUUID]
        )
        for p in alreadyConnected {
            peripheralsByID[p.identifier] = p
            upsertDiscovered(peripheral: p, rssi: -45, advertisesCanon: true, protocolKind: .cameraConnect)
        }

        isScanning = true
        lastStatusMessage = "正在扫描附近的佳能相机（支持 Camera Connect / BR-E1）…"
        appendLog("开始扫描 BLE")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func stopScanning() {
        centralManager?.stopScan()
        isScanning = false
    }

    public func connect(deviceID: UUID) {
        ensureInitialized()
        guard let central = centralManager, let peripheral = peripheralsByID[deviceID] else {
            onConnectionStateChange?(.error("未找到该蓝牙设备，请重新扫描"))
            return
        }

        stopScanning()
        if let existing = activePeripheral, existing.identifier != peripheral.identifier {
            central.cancelPeripheralConnection(existing)
        }

        resetCharacteristics()
        debugLogs.removeAll()
        activePeripheral = peripheral
        peripheral.delegate = self

        let name = peripheral.name ?? "Canon EOS"
        appendLog("连接目标: \(name)")
        lastStatusMessage = "正在与 \(name) 建立蓝牙连接…"
        onConnectionStateChange?(.connecting("正在通过蓝牙连接 \(name)…"))
        central.connect(peripheral, options: nil)
    }

    public func reconnectLastDeviceIfPossible() -> Bool {
        ensureInitialized()
        guard let central = centralManager, central.state == .poweredOn,
              let uuidStr = UserDefaults.standard.string(forKey: Self.lastPairedUUIDKey),
              let uuid = UUID(uuidString: uuidStr),
              let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first else {
            return false
        }
        peripheralsByID[uuid] = peripheral
        connect(deviceID: uuid)
        return true
    }

    public func disconnect() {
        stopScanning()
        pendingAutoReconnectAfterPowerOn = false
        pendingScanAfterPowerOn = false
        if let peripheral = activePeripheral {
            centralManager?.cancelPeripheralConnection(peripheral)
        }
        resetCharacteristics()
        activePeripheral = nil
        connectedDeviceID = nil
        connectedDeviceName = nil
        activeProtocol = .unknown
        isStartingWiFiAP = false
        lastStatusMessage = "已断开蓝牙连接"
    }

    private func resetCharacteristics() {
        fastReconnectFallbackTask?.cancel()
        fastReconnectFallbackTask = nil
        pairingCharacteristic = nil
        commandCharacteristic = nil
        handshakeStartChar = nil
        handshakeInfoChar = nil
        wifiControlChar = nil
        wifiStatusChar = nil
        wifiSSIDChar = nil
        wifiPasswordChar = nil
        coreShootingChar = nil
        handshakePhase = .idle
        expectedServiceDiscoveryCount = 0
        completedServiceDiscoveryCount = 0
        pendingNotifyUUIDs.removeAll()
        writeQueue.removeAll()
        isWritingQueuedItem = false
        isReadyForCommands = false
    }

    // MARK: - Sequential Write Queue (Prevents Canon EOS out-of-order disconnect)

    private func enqueueWrite(_ payload: Data, to char: CBCharacteristic, label: String) {
        writeQueue.append(QueuedWrite(characteristic: char, payload: payload, label: label))
        drainWriteQueue()
    }

    private func drainWriteQueue() {
        guard !isWritingQueuedItem, let peripheral = activePeripheral, !writeQueue.isEmpty else { return }
        let next = writeQueue.removeFirst()
        isWritingQueuedItem = true
        let hex = next.payload.prefix(8).map { String(format: "%02x", $0) }.joined()
        appendLog("写入 \(next.label) [\(hex)… (\(next.payload.count)B)]")
        let writeType: CBCharacteristicWriteType = next.characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(next.payload, for: next.characteristic, type: writeType)
        if writeType == .withoutResponse {
            isWritingQueuedItem = false
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                self?.drainWriteQueue()
            }
        }
    }

    // MARK: - Camera Connect Wi-Fi AP Handover

    public func requestWiFiCredentialsRefresh() {
        guard let ctrl = wifiControlChar else {
            onStatusToast?("相机 Wi-Fi 交接服务尚未就绪")
            return
        }
        handshakePhase = .waitingForWiFiInfo
        lastStatusMessage = "正在读取相机 Wi-Fi 名称与密码…"
        enqueueWrite(Data([0x0A]), to: ctrl, label: "WiFi初始化(0x0A)")
    }

    public func wakeUpCameraWiFiAP() {
        guard let ctrl = wifiControlChar else {
            onStatusToast?("请先在「连接到 Camera Connect」模式下完成蓝牙连接")
            return
        }

        if !wifiPassword.isEmpty {
            UIPasteboard.general.string = wifiPassword
            hasPasswordCopied = true
        }

        isStartingWiFiAP = true
        wifiAPStarted = false
        handshakePhase = .startingWiFiAP
        lastStatusMessage = "正在唤醒相机 Wi-Fi 热点…"
        enqueueWrite(Data([0x01]), to: ctrl, label: "唤醒WiFi热点(0x01)")
        onStatusToast?(wifiPassword.isEmpty ? "已发送唤醒相机 Wi-Fi 指令" : "已唤醒相机 Wi-Fi，密码已复制到剪贴板")
    }

    public func copyWiFiPassword() {
        guard !wifiPassword.isEmpty else { return }
        UIPasteboard.general.string = wifiPassword
        hasPasswordCopied = true
        onStatusToast?("已复制 Wi-Fi 密码：\(wifiPassword)")
    }

    // MARK: - Unified Shutter / Record / AF / Zoom Commands

    public func sendShutter(delay2s: Bool = false) {
        if activeProtocol == .cameraConnect, let shootChar = coreShootingChar {
            enqueueWrite(Data([0x00, 0x01]), to: shootChar, label: "快门按下")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, let ch = self.coreShootingChar else { return }
                self.enqueueWrite(Data([0x00, 0x02]), to: ch, label: "快门松开")
            }
            onStatusToast?("Camera Connect 蓝牙已触发快门")
            return
        }

        let mode: ModeBits = delay2s ? .delay2s : .immediate
        sendMomentaryCommand(button: .shutter, mode: mode, holdMs: 140)
        onStatusToast?(delay2s ? "蓝牙已触发 2 秒延时快门" : "蓝牙已触发相机快门")
    }

    public func sendAutofocus() {
        sendMomentaryCommand(button: .focus, mode: .immediate, holdMs: 320)
        onStatusToast?("蓝牙已触发自动对焦 (AF)")
    }

    public func sendMovieRecordToggle() {
        if activeProtocol == .cameraConnect, let shootChar = coreShootingChar {
            movieRecordingFlag.toggle()
            let payload: [UInt8] = movieRecordingFlag ? [0x00, 0x10] : [0x00, 0x11]
            enqueueWrite(Data(payload), to: shootChar, label: movieRecordingFlag ? "开始录像" : "停止录像")
            return
        }
        sendMomentaryCommand(button: .shutter, mode: .movie, holdMs: 160)
    }

    public func sendZoom(tele: Bool) {
        sendMomentaryCommand(button: tele ? .tele : .wide, mode: .immediate, holdMs: 220)
        onStatusToast?(tele ? "蓝牙变焦：拉近 (T)" : "蓝牙变焦：拉远 (W)")
    }

    private func sendMomentaryCommand(button: ButtonBits, mode: ModeBits, holdMs: UInt64) {
        guard let peripheral = activePeripheral,
              let cmdChar = commandCharacteristic,
              isReadyForCommands else {
            onStatusToast?("蓝牙遥控尚未就绪，请确认相机已完成配对")
            return
        }

        let pressByte = button.rawValue | mode.rawValue
        let releaseByte = mode.rawValue
        let writeType: CBCharacteristicWriteType = cmdChar.properties.contains(.write) ? .withResponse : .withoutResponse

        peripheral.writeValue(Data([pressByte]), for: cmdChar, type: writeType)

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(holdMs)))
            guard let self,
                  let active = self.activePeripheral,
                  let char = self.commandCharacteristic else { return }
            active.writeValue(Data([releaseByte]), for: char, type: writeType)
        }
    }

    // MARK: - Camera Connect Strict Handshake Sequence

    private func enableCameraConnectNotifications() {
        guard let peripheral = activePeripheral else { return }
        activeProtocol = .cameraConnect
        handshakePhase = .enablingNotifications
        pendingNotifyUUIDs.removeAll()

        let notifyTargets: [CBCharacteristic] = [handshakeStartChar, wifiControlChar, wifiStatusChar]
            .compactMap { $0 }
            .filter { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }

        if notifyTargets.isEmpty {
            appendLog("无可订阅特征，直接开始握手")
            beginCameraConnectHandshakeOrFastReconnect()
            return
        }

        lastStatusMessage = "正在开启蓝牙配对加密与通知，如弹出系统「配对」请点击配对…"
        for ch in notifyTargets {
            pendingNotifyUUIDs.insert(ch.uuid.uuidString)
            appendLog("订阅通知: \(ch.uuid.uuidString.prefix(8))")
            peripheral.setNotifyValue(true, for: ch)
        }
    }

    /// Already-paired cameras can skip the 0x01 OK prompt and jump straight to 0x0A Wi-Fi info (~1s silent reconnect).
    /// If the camera was reset or doesn't respond within 2.0s, fall back to full initial handshake.
    private func beginCameraConnectHandshakeOrFastReconnect() {
        guard let peripheral = activePeripheral else { return }
        let lastUUID = UserDefaults.standard.string(forKey: Self.lastPairedUUIDKey)
        let alreadyKnown = isPairedCameraConnect(peripheral.identifier) || lastUUID == peripheral.identifier.uuidString

        if alreadyKnown, wifiControlChar != nil {
            appendLog("检测到已配对机身，执行静默快速重连 (0x0A)")
            onConnectionStateChange?(.connecting("正在静默重连已配对相机…"))
            requestWiFiCredentialsRefresh()
            fastReconnectFallbackTask?.cancel()
            fastReconnectFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.0))
                guard let self, !Task.isCancelled else { return }
                if self.handshakePhase == .waitingForWiFiInfo {
                    self.appendLog("静默重连未收到响应，回退完整配对握手")
                    self.sendHandshakeStartPacket()
                }
            }
        } else {
            sendHandshakeStartPacket()
        }
    }

    private func sendHandshakeStartPacket() {
        guard let peripheral = activePeripheral else { return }
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastPairedUUIDKey)

        if let startChar = handshakeStartChar {
            handshakePhase = .awaitingUserConfirmation
            lastStatusMessage = "等待相机确认：请在相机屏幕按 OK（\(Self.deviceNameForCamera)）…"
            onConnectionStateChange?(.connecting("请在相机屏幕按 OK 确认配对 \(Self.deviceNameForCamera)…"))
            var payload = Data([0x01])
            payload.append(contentsOf: Self.deviceNameForCamera.utf8)
            enqueueWrite(payload, to: startChar, label: "握手启动(0x01+名称)")

            // If camera is already paired (e.g. after app reinstall) it ignores 0x01; probe 0x0A after 3.5s.
            if wifiControlChar != nil {
                fastReconnectFallbackTask?.cancel()
                fastReconnectFallbackTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(3.5))
                    guard let self, !Task.isCancelled else { return }
                    if self.handshakePhase == .awaitingUserConfirmation {
                        self.appendLog("未收到 OK 确认，自动尝试静默读取 Wi-Fi (0x0A)")
                        self.requestWiFiCredentialsRefresh()
                    }
                }
            }
        } else if wifiControlChar != nil {
            requestWiFiCredentialsRefresh()
        }
    }

    private func sendDeviceInfoAndRequestWiFi() {
        handshakePhase = .sendingDeviceInfo
        lastStatusMessage = "相机已确认，正在写入设备信息并读取 Wi-Fi…"

        if let infoChar = handshakeInfoChar {
            var idPacket = Data([0x03])
            idPacket.append(persistentClientDeviceID())
            enqueueWrite(idPacket, to: infoChar, label: "设备ID(0x03)")

            var namePacket = Data([0x04])
            namePacket.append(contentsOf: Self.deviceNameForCamera.utf8)
            enqueueWrite(namePacket, to: infoChar, label: "设备名(0x04)")

            enqueueWrite(Data([0x05, 0x01]), to: infoChar, label: "设备类型iOS(0x0501)")
        }

        if let ctrl = wifiControlChar {
            handshakePhase = .waitingForWiFiInfo
            enqueueWrite(Data([0x0A]), to: ctrl, label: "WiFi初始化(0x0A)")
        } else if let infoChar = handshakeInfoChar {
            enqueueWrite(Data([0x01]), to: infoChar, label: "握手结束(0x01)")
            markCameraConnectConnected()
        }
    }

    private func markCameraConnectConnected() {
        guard let peripheral = activePeripheral else { return }
        fastReconnectFallbackTask?.cancel()
        fastReconnectFallbackTask = nil
        handshakePhase = .ready
        isReadyForCommands = (coreShootingChar != nil || commandCharacteristic != nil)
        let name = peripheral.name ?? "Canon EOS"
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastPairedUUIDKey)
        markPairedCameraConnect(peripheral.identifier)
        lastStatusMessage = hasWiFiCredentials
            ? "已读取相机 Wi-Fi 信息，可一键唤醒热点"
            : "已连接 Camera Connect 蓝牙"

        let info = CameraDeviceInfo(
            productName: name,
            firmwareVersion: "BLE · Camera Connect",
            serialNumber: String(peripheral.identifier.uuidString.prefix(8)),
            ipAddress: wifiSSID.isEmpty ? "Bluetooth" : wifiSSID,
            transportMode: .bluetooth,
            batteryLevel: hasWiFiCredentials ? "Wi-Fi就绪" : "BLE",
            supportedAPIVersions: ["Camera Connect BLE"]
        )
        onConnectionStateChange?(.connected(info))
    }

    // MARK: - Helpers

    private func parseNullTerminatedString(_ data: Data) -> String {
        let trimmed = data.prefix(while: { $0 != 0x00 })
        return String(decoding: trimmed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func friendlyBLEError(_ error: Error?) -> String {
        guard let error else { return "蓝牙连接失败" }
        let ns = error as NSError
        if ns.domain == CBErrorDomain, ns.code == CBError.peerRemovedPairingInformation.rawValue {
            return "旧蓝牙密钥冲突：请先在 iPhone「设置 → 蓝牙」中忽略相机设备，再回到这里重新配对。"
        }
        return error.localizedDescription
    }

    private func upsertDiscovered(
        peripheral: CBPeripheral,
        rssi: Int,
        advertisesCanon: Bool,
        protocolKind: CanonBLEProtocolKind
    ) {
        let rawName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = rawName.lowercased()
        let looksLikeCanon = advertisesCanon
            || lower.contains("canon")
            || lower.contains("eos")
            || lower.contains("r6")
            || lower.contains("r5")
            || lower.contains("r7")
            || lower.contains("r8")
            || lower.contains("r50")
            || lower.contains("powershot")

        guard looksLikeCanon || (showAllNamedDevices && !rawName.isEmpty) else { return }

        let displayName = rawName.isEmpty ? "Canon 蓝牙设备 (\(peripheral.identifier.uuidString.prefix(4)))" : rawName
        let item = DiscoveredCanonBLEDevice(
            id: peripheral.identifier,
            name: displayName,
            rssi: rssi,
            advertisesCanonService: advertisesCanon,
            protocolKind: protocolKind
        )

        if let idx = discoveredDevices.firstIndex(where: { $0.id == item.id }) {
            let existing = discoveredDevices[idx]
            let bestKind: CanonBLEProtocolKind = protocolKind != .unknown ? protocolKind : existing.protocolKind
            discoveredDevices[idx] = DiscoveredCanonBLEDevice(
                id: item.id,
                name: item.name,
                rssi: item.rssi,
                advertisesCanonService: item.advertisesCanonService || existing.advertisesCanonService,
                protocolKind: bestKind
            )
        } else {
            discoveredDevices.append(item)
            discoveredDevices.sort { lhs, rhs in
                if lhs.advertisesCanonService != rhs.advertisesCanonService {
                    return lhs.advertisesCanonService
                }
                if lhs.protocolKind != rhs.protocolKind {
                    return lhs.protocolKind == .cameraConnect
                }
                return lhs.rssi > rhs.rssi
            }
        }
    }

    private func stateDescription(for state: CBManagerState) -> String {
        switch state {
        case .poweredOn: "蓝牙已就绪"
        case .poweredOff: "请先在 iPhone 控制中心打开蓝牙"
        case .unauthorized: "请在 iPhone「设置 → 微影」中允许蓝牙权限"
        case .unsupported: "当前设备不支持低功耗蓝牙"
        case .resetting: "系统蓝牙正在重置…"
        default: "正在初始化蓝牙…"
        }
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension CanonBluetoothRemoteClient: CBCentralManagerDelegate, CBPeripheralDelegate {
    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            self.bluetoothState = state
            self.lastStatusMessage = self.stateDescription(for: state)
            if state == .poweredOn {
                if self.pendingAutoReconnectAfterPowerOn {
                    self.pendingAutoReconnectAfterPowerOn = false
                    if !self.reconnectLastDeviceIfPossible() {
                        self.startScanning()
                    }
                } else if self.pendingScanAfterPowerOn {
                    self.pendingScanAfterPowerOn = false
                    self.startScanning()
                }
            } else if state == .poweredOff || state == .unauthorized {
                self.isScanning = false
                self.isReadyForCommands = false
            }
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertisedUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hasCameraConnect = advertisedUUIDs.contains(Self.handshakeServiceUUID)
            || advertisedUUIDs.contains(Self.wifiServiceUUID)
            || advertisedUUIDs.contains(Self.coreServiceUUID)
        let hasBRE1 = advertisedUUIDs.contains(Self.canonServiceUUID)
        let advertisesCanon = hasCameraConnect || hasBRE1
        let kind: CanonBLEProtocolKind = hasCameraConnect ? .cameraConnect : (hasBRE1 ? .brE1 : .unknown)
        let rssiValue = RSSI.intValue
        nonisolated(unsafe) let discoveredPeripheral = peripheral
        MainActor.assumeIsolated {
            self.peripheralsByID[discoveredPeripheral.identifier] = discoveredPeripheral
            self.upsertDiscovered(
                peripheral: discoveredPeripheral,
                rssi: rssiValue,
                advertisesCanon: advertisesCanon,
                protocolKind: kind
            )
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        nonisolated(unsafe) let connectedPeripheral = peripheral
        MainActor.assumeIsolated {
            self.connectedDeviceID = connectedPeripheral.identifier
            self.connectedDeviceName = connectedPeripheral.name ?? "Canon EOS"
            self.appendLog("BLE 已连接，发现全部服务…")
            self.lastStatusMessage = "已连接蓝牙，正在发现相机 GATT 服务…"
            // Discover ALL services so we can log exact UUIDs on EOS R6 V / R6 Mark II
            connectedPeripheral.discoverServices(nil)
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            let detail = self.friendlyBLEError(error)
            self.appendLog("连接失败: \(detail)")
            self.lastStatusMessage = detail
            self.isReadyForCommands = false
            self.isStartingWiFiAP = false
            self.onConnectionStateChange?(.error(detail))
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            let wasStartingWiFi = self.isStartingWiFiAP || self.handshakePhase == .startingWiFiAP
            self.isReadyForCommands = false
            self.isStartingWiFiAP = false
            self.writeQueue.removeAll()
            self.isWritingQueuedItem = false
            self.commandCharacteristic = nil
            self.pairingCharacteristic = nil
            self.handshakeStartChar = nil
            self.handshakeInfoChar = nil
            self.wifiControlChar = nil
            self.wifiStatusChar = nil
            self.wifiSSIDChar = nil
            self.wifiPasswordChar = nil
            self.coreShootingChar = nil
            self.connectedDeviceID = nil
            self.connectedDeviceName = nil

            if wasStartingWiFi {
                self.wifiAPStarted = true
                self.appendLog("相机已按预期断开 BLE 并启动 Wi-Fi 热点")
                self.lastStatusMessage = "相机 Wi-Fi 热点已启动（密码已复制），请切入 Wi-Fi 后连接 PTP/IP"
                self.onStatusToast?("相机热点已唤醒，请去系统 Wi-Fi 连接 \(self.wifiSSID)")
                return
            }

            if let error {
                let detail = self.friendlyBLEError(error)
                self.appendLog("蓝牙断开: \(detail)")
                self.lastStatusMessage = "蓝牙已断开：\(detail)"
                self.onConnectionStateChange?(.error("蓝牙连接断开：\(detail)"))
            } else {
                self.appendLog("蓝牙主动断开")
                self.lastStatusMessage = "蓝牙已断开"
                self.onConnectionStateChange?(.disconnected)
            }
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let errorText = error?.localizedDescription
        nonisolated(unsafe) let active = peripheral
        MainActor.assumeIsolated {
            if let errorText {
                self.appendLog("发现服务失败: \(errorText)")
                self.onConnectionStateChange?(.error("发现蓝牙服务失败：\(errorText)"))
                return
            }
            guard let services = active.services, !services.isEmpty else {
                self.appendLog("未发现任何蓝牙服务")
                self.onConnectionStateChange?(.error("未发现佳能蓝牙服务（请保持相机在「连接到 Camera Connect」界面）"))
                return
            }

            let allUUIDs = services.map { String($0.uuid.uuidString.prefix(8)) }.joined(separator: ", ")
            self.appendLog("发现服务(\(services.count)): \(allUUIDs)")

            var targetServices: [CBService] = []
            for service in services {
                if service.uuid == Self.handshakeServiceUUID
                    || service.uuid == Self.wifiServiceUUID
                    || service.uuid == Self.coreServiceUUID
                    || service.uuid == Self.canonServiceUUID {
                    targetServices.append(service)
                    active.discoverCharacteristics(nil, for: service)
                }
            }

            if targetServices.isEmpty {
                self.onConnectionStateChange?(.error("未发现支持的佳能服务（发现: \(allUUIDs)）"))
                return
            }
            self.expectedServiceDiscoveryCount = targetServices.count
            self.completedServiceDiscoveryCount = 0
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let errorText = error?.localizedDescription
        nonisolated(unsafe) let active = peripheral
        nonisolated(unsafe) let targetService = service
        MainActor.assumeIsolated {
            if let errorText {
                self.appendLog("特征发现错误: \(errorText)")
                self.lastStatusMessage = "读取蓝牙特征失败：\(errorText)"
            }
            if let characteristics = targetService.characteristics {
                let charList = characteristics.map { String($0.uuid.uuidString.prefix(8)) }.joined(separator: ",")
                self.appendLog("服务 \(targetService.uuid.uuidString.prefix(8)) 特征: \(charList)")
                for char in characteristics {
                    switch char.uuid {
                    case Self.handshakeStartCharUUID:
                        self.handshakeStartChar = char
                    case Self.handshakeInfoCharUUID:
                        self.handshakeInfoChar = char
                    case Self.wifiControlCharUUID:
                        self.wifiControlChar = char
                    case Self.wifiStatusCharUUID:
                        self.wifiStatusChar = char
                    case Self.wifiSSIDCharUUID:
                        self.wifiSSIDChar = char
                    case Self.wifiPasswordCharUUID:
                        self.wifiPasswordChar = char
                    case Self.coreShootingCharUUID:
                        self.coreShootingChar = char
                    case Self.pairingCharUUID:
                        self.pairingCharacteristic = char
                    case Self.commandCharUUID:
                        self.commandCharacteristic = char
                    default:
                        break
                    }
                }
            }

            self.completedServiceDiscoveryCount += 1
            guard self.completedServiceDiscoveryCount >= self.expectedServiceDiscoveryCount else { return }

            if self.handshakeStartChar != nil || self.wifiControlChar != nil {
                self.enableCameraConnectNotifications()
                return
            }

            if let pairChar = self.pairingCharacteristic {
                let writeType: CBCharacteristicWriteType = pairChar.properties.contains(.write) ? .withResponse : .withoutResponse
                active.writeValue(Data([0x03]), for: pairChar, type: writeType)
            }

            if self.commandCharacteristic != nil {
                self.activeProtocol = .brE1
                self.isReadyForCommands = true
                let name = active.name ?? "Canon EOS"
                UserDefaults.standard.set(active.identifier.uuidString, forKey: Self.lastPairedUUIDKey)
                self.lastStatusMessage = "BR-E1 蓝牙遥控已就绪"
                let info = CameraDeviceInfo(
                    productName: name,
                    firmwareVersion: "BLE · BR-E1",
                    serialNumber: String(active.identifier.uuidString.prefix(8)),
                    ipAddress: "Bluetooth",
                    transportMode: .bluetooth,
                    batteryLevel: "BLE",
                    supportedAPIVersions: ["BR-E1 GATT"]
                )
                self.onConnectionStateChange?(.connected(info))
                self.onStatusToast?("蓝牙已连上 \(name)，可直接按快门 / 录像")
            } else {
                self.onConnectionStateChange?(.error("相机未暴露佳能指令特征，请在机身重新配对"))
            }
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let errorText = error?.localizedDescription
        nonisolated(unsafe) let targetChar = characteristic
        MainActor.assumeIsolated {
            let shortID = String(targetChar.uuid.uuidString.prefix(8))
            if let errorText {
                self.appendLog("订阅 \(shortID) 失败: \(errorText)")
            } else {
                self.appendLog("订阅 \(shortID) 成功 (notify=\(targetChar.isNotifying))")
            }

            self.pendingNotifyUUIDs.remove(targetChar.uuid.uuidString)
            if self.handshakePhase == .enablingNotifications && self.pendingNotifyUUIDs.isEmpty {
                self.beginCameraConnectHandshakeOrFastReconnect()
            }
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let value = characteristic.value ?? Data()
        let errorText = error?.localizedDescription
        nonisolated(unsafe) let active = peripheral
        nonisolated(unsafe) let targetChar = characteristic
        MainActor.assumeIsolated {
            let shortID = String(targetChar.uuid.uuidString.prefix(8))
            if let errorText {
                self.appendLog("读取 \(shortID) 失败: \(errorText)")
                self.lastStatusMessage = "读取特征失败：\(errorText)"
                return
            }

            let hex = value.prefix(12).map { String(format: "%02x", $0) }.joined()
            self.appendLog("收到 \(shortID): \(hex) (\(value.count)B)")

            switch targetChar.uuid {
            case Self.handshakeStartCharUUID:
                guard let first = value.first else { return }
                if first == 0x02 {
                    self.appendLog("机身已按 OK 确认配对")
                    self.sendDeviceInfoAndRequestWiFi()
                } else if first == 0x03 {
                    self.handshakePhase = .idle
                    self.lastStatusMessage = "相机取消了配对请求"
                    self.onConnectionStateChange?(.error("你在相机上取消了配对确认，请重新连接并在机身按 OK"))
                }

            case Self.wifiControlCharUUID:
                self.fastReconnectFallbackTask?.cancel()
                self.fastReconnectFallbackTask = nil
                // Bytes [4..7] encode the camera AP IPv4 in little-endian (e.g. 02 01 a8 c0 -> 192.168.1.2)
                if value.count >= 8 {
                    let b0 = value[7], b1 = value[6], b2 = value[5], b3 = value[4]
                    if b0 == 192 || b0 == 10 || b0 == 172 {
                        let ip = "\(b0).\(b1).\(b2).\(b3)"
                        self.discoveredCameraIP = ip
                        self.appendLog("解析相机 IP: \(ip)")
                    }
                }
                if let ssidChar = self.wifiSSIDChar { active.readValue(for: ssidChar) }
                if let pwdChar = self.wifiPasswordChar { active.readValue(for: pwdChar) }
                if let infoChar = self.handshakeInfoChar {
                    self.enqueueWrite(Data([0x01]), to: infoChar, label: "握手结束(0x01)")
                }

            case Self.wifiStatusCharUUID:
                if value.count >= 2 && value[0] == 0x01 && value[1] == 0x03 {
                    self.wifiAPStarted = true
                    self.isStartingWiFiAP = false
                    self.lastStatusMessage = "相机 Wi-Fi 热点已启动！密码已复制"
                    self.onStatusToast?("热点 \(self.wifiSSID) 已启动，去系统 Wi-Fi 粘贴密码即可")
                }

            case Self.wifiSSIDCharUUID:
                let ssid = self.parseNullTerminatedString(value)
                self.appendLog("解析 SSID: \(ssid)")
                if !ssid.isEmpty {
                    self.wifiSSID = ssid
                }
                self.markCameraConnectConnected()
                if !self.wifiSSID.isEmpty && !self.wifiPassword.isEmpty {
                    self.onWiFiCredentialsReady?(self.wifiSSID, self.wifiPassword)
                }

            case Self.wifiPasswordCharUUID:
                let pwd = self.parseNullTerminatedString(value)
                self.appendLog("解析密码: \(pwd.isEmpty ? "<空>" : "已获取(\(pwd.count)位)")")
                if !pwd.isEmpty {
                    self.wifiPassword = pwd
                    UIPasteboard.general.string = pwd
                    self.hasPasswordCopied = true
                }
                self.markCameraConnectConnected()
                if !self.wifiSSID.isEmpty && !self.wifiPassword.isEmpty {
                    self.onWiFiCredentialsReady?(self.wifiSSID, self.wifiPassword)
                }

            default:
                break
            }
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let errorText = error?.localizedDescription
        nonisolated(unsafe) let targetChar = characteristic
        MainActor.assumeIsolated {
            let shortID = String(targetChar.uuid.uuidString.prefix(8))
            if let errorText {
                self.appendLog("写入 \(shortID) 失败: \(errorText)")
                self.lastStatusMessage = "蓝牙写入提示：\(errorText)"
            } else {
                self.appendLog("写入 \(shortID) 确认 OK")
            }
            self.isWritingQueuedItem = false
            self.drainWriteQueue()
        }
    }
}
