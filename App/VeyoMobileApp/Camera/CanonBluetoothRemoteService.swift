import CoreBluetooth
import Foundation
import Observation
import VeyoMobileCore

public struct DiscoveredCanonBLEDevice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let advertisesCanonService: Bool
}

/// Canon BLE Remote Control client implementing the standard Canon BR-E1 GATT protocol:
/// - Service UUID:        00050000-0000-1000-0000-d8492fffa821
/// - Pairing Char UUID:   00050002-0000-1000-0000-d8492fffa821  (write 0x03 to initiate pairing)
/// - Command Char UUID:   00050003-0000-1000-0000-d8492fffa821  (1-byte bitmask: button | mode)
///
/// Works with EOS R6 V, EOS R6 Mark II, EOS R6, EOS R5, EOS R7, EOS R8, EOS R50, etc.
@MainActor
@Observable
public final class CanonBluetoothRemoteClient: NSObject {
    nonisolated(unsafe) public static let canonServiceUUID = CBUUID(string: "00050000-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let pairingCharUUID = CBUUID(string: "00050002-0000-1000-0000-d8492fffa821")
    nonisolated(unsafe) public static let commandCharUUID = CBUUID(string: "00050003-0000-1000-0000-d8492fffa821")

    // Command bitmask constants (Canon BR-E1 protocol)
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

    public var bluetoothState: CBManagerState = .unknown
    public var isScanning: Bool = false
    public var showAllNamedDevices: Bool = false
    public var discoveredDevices: [DiscoveredCanonBLEDevice] = []
    public var connectedDeviceName: String?
    public var connectedDeviceID: UUID?
    public var isReadyForCommands: Bool = false
    public var lastStatusMessage: String = "点击扫描以查找附近的佳能相机"

    public var onConnectionStateChange: ((CameraConnectionState) -> Void)?
    public var onStatusToast: ((String) -> Void)?

    @ObservationIgnored private var centralManager: CBCentralManager?
    @ObservationIgnored private var peripheralsByID: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var activePeripheral: CBPeripheral?
    @ObservationIgnored private var pairingCharacteristic: CBCharacteristic?
    @ObservationIgnored private var commandCharacteristic: CBCharacteristic?
    @ObservationIgnored private var pendingScanAfterPowerOn: Bool = false

    private static let lastPairedUUIDKey = "veyo.canonBLE.lastDeviceUUID"

    public override init() {
        super.init()
    }

    public func ensureInitialized() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: .main)
        }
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
        // Include any Canon camera already connected at the OS level
        let alreadyConnected = central.retrieveConnectedPeripherals(withServices: [Self.canonServiceUUID])
        for p in alreadyConnected {
            peripheralsByID[p.identifier] = p
            upsertDiscovered(peripheral: p, rssi: -45, advertisesCanon: true)
        }

        isScanning = true
        lastStatusMessage = "正在扫描附近的佳能蓝牙相机…"
        // Scan broadly so cameras advertising Canon service UUID OR Canon/EOS names are all discovered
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

        activePeripheral = peripheral
        peripheral.delegate = self
        pairingCharacteristic = nil
        commandCharacteristic = nil
        isReadyForCommands = false

        let name = peripheral.name ?? "Canon EOS"
        lastStatusMessage = "正在与 \(name) 建立蓝牙配对…"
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
        if let peripheral = activePeripheral {
            centralManager?.cancelPeripheralConnection(peripheral)
        }
        activePeripheral = nil
        pairingCharacteristic = nil
        commandCharacteristic = nil
        connectedDeviceID = nil
        connectedDeviceName = nil
        isReadyForCommands = false
        lastStatusMessage = "已断开蓝牙连接"
    }

    // MARK: - BR-E1 Remote Commands

    public func sendShutter(delay2s: Bool = false) {
        let mode: ModeBits = delay2s ? .delay2s : .immediate
        sendMomentaryCommand(button: .shutter, mode: mode, holdMs: 140)
        onStatusToast?(delay2s ? "蓝牙已触发 2 秒延时快门" : "蓝牙已触发相机快门")
    }

    public func sendAutofocus() {
        sendMomentaryCommand(button: .focus, mode: .immediate, holdMs: 320)
        onStatusToast?("蓝牙已触发自动对焦 (AF)")
    }

    public func sendMovieRecordToggle() {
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

    // MARK: - Helpers

    private func upsertDiscovered(peripheral: CBPeripheral, rssi: Int, advertisesCanon: Bool) {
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
            advertisesCanonService: advertisesCanon
        )

        if let idx = discoveredDevices.firstIndex(where: { $0.id == item.id }) {
            discoveredDevices[idx] = item
        } else {
            discoveredDevices.append(item)
            discoveredDevices.sort { lhs, rhs in
                if lhs.advertisesCanonService != rhs.advertisesCanonService {
                    return lhs.advertisesCanonService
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
            if state == .poweredOn && self.pendingScanAfterPowerOn {
                self.pendingScanAfterPowerOn = false
                self.startScanning()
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
        let advertisesCanon = advertisedUUIDs.contains(Self.canonServiceUUID)
        let rssiValue = RSSI.intValue
        nonisolated(unsafe) let discoveredPeripheral = peripheral
        MainActor.assumeIsolated {
            self.peripheralsByID[discoveredPeripheral.identifier] = discoveredPeripheral
            self.upsertDiscovered(peripheral: discoveredPeripheral, rssi: rssiValue, advertisesCanon: advertisesCanon)
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        nonisolated(unsafe) let connectedPeripheral = peripheral
        MainActor.assumeIsolated {
            self.connectedDeviceID = connectedPeripheral.identifier
            self.connectedDeviceName = connectedPeripheral.name ?? "Canon EOS"
            self.lastStatusMessage = "已连接蓝牙，正在握手佳能遥控服务…"
            connectedPeripheral.discoverServices([Self.canonServiceUUID])
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let detail = error?.localizedDescription ?? "蓝牙连接失败"
        MainActor.assumeIsolated {
            self.lastStatusMessage = detail
            self.isReadyForCommands = false
            self.onConnectionStateChange?(.error("蓝牙连接失败：\(detail)"))
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        let errorText = error?.localizedDescription
        MainActor.assumeIsolated {
            self.isReadyForCommands = false
            self.commandCharacteristic = nil
            self.pairingCharacteristic = nil
            self.connectedDeviceID = nil
            self.connectedDeviceName = nil
            if let errorText {
                self.lastStatusMessage = "蓝牙已断开：\(errorText)"
                self.onConnectionStateChange?(.error("蓝牙连接断开：\(errorText)"))
            } else {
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
                self.onConnectionStateChange?(.error("发现蓝牙服务失败：\(errorText)"))
                return
            }
            guard let services = active.services,
                  let canonService = services.first(where: { $0.uuid == Self.canonServiceUUID }) else {
                self.onConnectionStateChange?(.error("未发现佳能蓝牙遥控服务（请确认相机已进入「无线遥控器配对」界面）"))
                return
            }
            active.discoverCharacteristics([Self.pairingCharUUID, Self.commandCharUUID], for: canonService)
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
                self.onConnectionStateChange?(.error("读取蓝牙特征失败：\(errorText)"))
                return
            }
            guard let characteristics = targetService.characteristics else { return }
            for char in characteristics {
                if char.uuid == Self.pairingCharUUID {
                    self.pairingCharacteristic = char
                } else if char.uuid == Self.commandCharUUID {
                    self.commandCharacteristic = char
                }
            }

            if let pairChar = self.pairingCharacteristic {
                // Standard Canon BR-E1 pairing trigger: single byte 0x03 (blank remote name avoids firmware reboot lockup)
                let writeType: CBCharacteristicWriteType = pairChar.properties.contains(.write) ? .withResponse : .withoutResponse
                active.writeValue(Data([0x03]), for: pairChar, type: writeType)
            }

            if self.commandCharacteristic != nil {
                self.isReadyForCommands = true
                let name = active.name ?? "Canon EOS"
                UserDefaults.standard.set(active.identifier.uuidString, forKey: Self.lastPairedUUIDKey)
                self.lastStatusMessage = "蓝牙遥控已就绪"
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
                self.onConnectionStateChange?(.error("相机未暴露佳能遥控指令特征，请在机身「无线遥控器」菜单重新配对"))
            }
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let errorText = error?.localizedDescription
        MainActor.assumeIsolated {
            if let errorText {
                self.lastStatusMessage = "蓝牙写入提示：\(errorText)"
            }
        }
    }
}
