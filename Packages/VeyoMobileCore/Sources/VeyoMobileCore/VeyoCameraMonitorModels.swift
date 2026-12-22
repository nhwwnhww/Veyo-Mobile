import CoreGraphics
import Foundation

/// Transport protocol used by Veyo's External Camera Field Monitor.
/// Designed so Phase 1 (Route A: Wi-Fi CCAPI & PTP/IP) and future Route C (Type-C UVC / Hybrid)
/// share the exact same monitoring HUD, LUT pipeline, and media import workflow.
public enum CameraMonitorTransportMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case bluetooth = "bluetooth"
    case ccapi = "ccapi"
    case ptpip = "ptpip"
    case mock = "mock"
    case uvcExternal = "uvc"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bluetooth: "佳能蓝牙遥控"
        case .ccapi: "Canon CCAPI"
        case .ptpip: "Canon PTP/IP"
        case .mock: "模拟监看源"
        case .uvcExternal: "Type-C UVC"
        }
    }

    public var subtitle: String {
        switch self {
        case .bluetooth: "BLE 极速免配网 · 支持快门、2秒延时、AF 对焦、录像与电动变焦（BR-E1 协议）"
        case .ccapi: "Wi-Fi HTTPS/HTTP REST · 实时取景、调参、LUT 监看与 SD 卡导图"
        case .ptpip: "Wi-Fi TCP 15740 · 佳能 R6 V / R6 II 通用无线协议"
        case .mock: "内置 C-Log3 测试图，随时调试 LUT / 峰值 / 斑马纹"
        case .uvcExternal: "路线 C 预留 · iPad/Mac 免驱 4K60（iPhone 待系统开放）"
        }
    }

    public var systemImage: String {
        switch self {
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .ccapi: "wifi.router"
        case .ptpip: "antenna.radiowaves.left.and.right"
        case .mock: "wand.and.rays"
        case .uvcExternal: "cable.connector.horizontal"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .bluetooth: 0
        case .ccapi: 443
        case .ptpip: 15740
        case .mock: 0
        case .uvcExternal: 0
        }
    }
}

public struct CameraDeviceInfo: Equatable, Sendable {
    public var productName: String
    public var firmwareVersion: String
    public var serialNumber: String
    public var ipAddress: String
    public var transportMode: CameraMonitorTransportMode
    public var batteryLevel: String
    public var supportedAPIVersions: [String]

    public init(
        productName: String,
        firmwareVersion: String = "",
        serialNumber: String = "",
        ipAddress: String = "",
        transportMode: CameraMonitorTransportMode,
        batteryLevel: String = "—",
        supportedAPIVersions: [String] = []
    ) {
        self.productName = productName
        self.firmwareVersion = firmwareVersion
        self.serialNumber = serialNumber
        self.ipAddress = ipAddress
        self.transportMode = transportMode
        self.batteryLevel = batteryLevel
        self.supportedAPIVersions = supportedAPIVersions
    }
}

public enum CameraConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(String)
    case connected(CameraDeviceInfo)
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isConnecting: Bool {
        if case .connecting = self { return true }
        return false
    }

    public var connectedDevice: CameraDeviceInfo? {
        if case .connected(let info) = self { return info }
        return nil
    }
}

public struct CameraExposureTelemetry: Equatable, Sendable {
    public var iso: String
    public var shutterSpeed: String
    public var aperture: String
    public var exposureCompensation: String
    public var whiteBalance: String
    public var shootingMode: String
    public var isRecording: Bool
    public var liveFPS: Double
    public var availableISOs: [String]
    public var availableShutters: [String]
    public var availableApertures: [String]
    public var availableWBs: [String]

    public init(
        iso: String = "AUTO",
        shutterSpeed: String = "1/125",
        aperture: String = "f/2.8",
        exposureCompensation: String = "0.0",
        whiteBalance: String = "AWB",
        shootingMode: String = "M",
        isRecording: Bool = false,
        liveFPS: Double = 0,
        availableISOs: [String] = [],
        availableShutters: [String] = [],
        availableApertures: [String] = [],
        availableWBs: [String] = []
    ) {
        self.iso = iso
        self.shutterSpeed = shutterSpeed
        self.aperture = aperture
        self.exposureCompensation = exposureCompensation
        self.whiteBalance = whiteBalance
        self.shootingMode = shootingMode
        self.isRecording = isRecording
        self.liveFPS = liveFPS
        self.availableISOs = availableISOs
        self.availableShutters = availableShutters
        self.availableApertures = availableApertures
        self.availableWBs = availableWBs
    }
}

public struct CameraStorageItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let filename: String
    public let directory: String
    public let fileSizeBytes: Int64?
    public let assetType: MediaAssetType
    public let isRAW: Bool
    public let thumbnailURL: URL?
    public let downloadURL: URL

    public init(
        id: String,
        filename: String,
        directory: String,
        fileSizeBytes: Int64? = nil,
        assetType: MediaAssetType,
        isRAW: Bool,
        thumbnailURL: URL?,
        downloadURL: URL
    ) {
        self.id = id
        self.filename = filename
        self.directory = directory
        self.fileSizeBytes = fileSizeBytes
        self.assetType = assetType
        self.isRAW = isRAW
        self.thumbnailURL = thumbnailURL
        self.downloadURL = downloadURL
    }

    public var formatBadge: String {
        let ext = (filename as NSString).pathExtension.uppercased()
        return ext.isEmpty ? (assetType == .video ? "MOV" : "JPG") : ext
    }
}

public enum MonitorFrameGuide: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case ratio239 = "2.39:1"
    case ratio169 = "16:9"
    case ratio916 = "9:16"
    case ratio43 = "4:3"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: "无遮幅"
        case .ratio239: "2.39:1"
        case .ratio169: "16:9"
        case .ratio916: "9:16 竖屏"
        case .ratio43: "4:3"
        }
    }

    public var aspectWidthOverHeight: CGFloat? {
        switch self {
        case .off: nil
        case .ratio239: 2.39
        case .ratio169: 16.0 / 9.0
        case .ratio916: 9.0 / 16.0
        case .ratio43: 4.0 / 3.0
        }
    }
}

/// Built-in LUT selection for real-time field monitoring.
public enum MonitorLUTSelection: Equatable, Hashable, Sendable {
    case none
    case builtInCLog3ToRec709
    case importedCube(id: String, name: String)

    public var displayName: String {
        switch self {
        case .none: "原片 (Log)"
        case .builtInCLog3ToRec709: "C-Log3 还原"
        case .importedCube(_, let name): name
        }
    }

    public var isActive: Bool {
        self != .none
    }
}

public enum CameraAFStatus: String, Equatable, Sendable {
    case inactive
    case standby
    case tracking
    case locked
    case failed

    public var badgeLabel: String? {
        switch self {
        case .inactive: nil
        case .standby: nil
        case .tracking: "AF 追焦"
        case .locked: "AF 合焦"
        case .failed: "未合焦"
        }
    }
}

public enum CameraLiveViewQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case smooth = "smooth"
    case highQuality = "high"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .smooth: "流畅"
        case .highQuality: "高清"
        }
    }

    public var title: String {
        switch self {
        case .smooth: "流畅预览（低清高帧）"
        case .highQuality: "高清预览（细节优先）"
        }
    }

    public var subtitle: String {
        switch self {
        case .smooth: "向相机请求小尺寸预览流（PC_Small），单帧体积更小、帧率更高、延迟更低"
        case .highQuality: "向相机请求标准高清预览流（PC），画面更锐利，适合细看构图与合焦，帧率较低"
        }
    }
}

public struct CameraAFFrame: Equatable, Sendable {
    /// Normalized coordinates in [0, 1] relative to the raw sensor LiveView frame.
    public let normalizedRect: CGRect
    public let status: CameraAFStatus
    public let rawStatusCode: UInt32
    public let isPrimary: Bool

    public init(
        normalizedRect: CGRect,
        status: CameraAFStatus,
        rawStatusCode: UInt32 = 0,
        isPrimary: Bool = true
    ) {
        self.normalizedRect = normalizedRect
        self.status = status
        self.rawStatusCode = rawStatusCode
        self.isPrimary = isPrimary
    }
}

public struct MonitorOverlayConfig: Equatable, Sendable {
    public var showGrid: Bool = true
    public var showHistogram: Bool = true
    public var showFocusPeaking: Bool = false
    public var showZebra: Bool = false
    public var zebraThreshold: Double = 0.92
    public var frameGuide: MonitorFrameGuide = .off
    public var lutSelection: MonitorLUTSelection = .none
    public var lutIntensity: Double = 1.0
    public var isHoldingOriginal: Bool = false
    /// Show live camera AF focus/tracking box and focus-lock indicator.
    public var showAFOverlay: Bool = true
    /// Manual extra rotation in 90-degree clockwise steps (0, 1, 2, 3) on top of EXIF orientation.
    public var rotationQuarterTurns: Int = 0
    /// When phone is landscape and camera feed is portrait, center-crop fill by default.
    public var landscapePortraitFillCrop: Bool = true

    public init() {}
}

public struct CameraMonitorPresetProfile: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let mode: CameraMonitorTransportMode
    public let host: String
    public let port: Int

    public static let defaults: [CameraMonitorPresetProfile] = [
        CameraMonitorPresetProfile(
            id: "canon-ble-remote",
            name: "佳能蓝牙遥控 (BR-E1 协议)",
            subtitle: "免输入 IP · 一键扫描配对 EOS R6 V / R6 Mark II 无线快门与录像",
            mode: .bluetooth,
            host: "Bluetooth",
            port: 0
        ),
        CameraMonitorPresetProfile(
            id: "canon-r6v-ccapi",
            name: "EOS R6 V · CCAPI (HTTPS)",
            subtitle: "Wi-Fi 实时监看与导图 · 默认端口 443（自动匹配机身版本）",
            mode: .ccapi,
            host: "192.168.1.2",
            port: 443
        ),
        CameraMonitorPresetProfile(
            id: "canon-r6ii-ccapi",
            name: "EOS R6 Mark II · CCAPI (HTTPS)",
            subtitle: "固件 1.7.0+ CCAPI 默认 443（自动兼容旧版 8080）",
            mode: .ccapi,
            host: "192.168.1.2",
            port: 443
        ),
        CameraMonitorPresetProfile(
            id: "canon-r6v-ptpip",
            name: "EOS R6 V · PTP/IP",
            subtitle: "相机 Wi-Fi 遥控默认地址（无需激活 CCAPI）",
            mode: .ptpip,
            host: "192.168.1.2",
            port: 15740
        ),
        CameraMonitorPresetProfile(
            id: "mock-clog3",
            name: "模拟监看信号源 (C-Log3)",
            subtitle: "无真机时测试 LUT 还原、直方图、峰值对焦与斑马纹",
            mode: .mock,
            host: "localhost",
            port: 0
        )
    ]
}
