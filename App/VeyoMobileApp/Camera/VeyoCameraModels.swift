import Foundation
import VeyoMobileCore

/// Shooting mode: beginner-friendly Auto mode vs. Pro manual control mode.
public enum CameraShootingMode: String, CaseIterable, Identifiable, Sendable {
    case auto
    case pro

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: "普通"
        case .pro: "专业"
        }
    }
}

/// Photo capture file format.
public enum CameraCaptureFormat: String, CaseIterable, Identifiable, Sendable {
    case heif
    case raw
    case live

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .heif: "HEIF"
        case .raw: "RAW"
        case .live: "LIVE"
        }
    }

    public var displayName: String {
        switch self {
        case .heif: "HEIF 高效原片"
        case .raw: "Apple ProRAW"
        case .live: "实况照片 Live"
        }
    }

    public var fileExtension: String {
        switch self {
        case .heif: "heic"
        case .raw: "dng"
        case .live: "heic"
        }
    }
}

/// Viewfinder framing aspect ratio guide (non-destructive crop or framing guide).
public enum CameraAspectRatio: String, CaseIterable, Identifiable, Sendable {
    case fourThree
    case threeTwo
    case sixteenNine
    case square

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .fourThree: "4:3"
        case .threeTwo: "3:2"
        case .sixteenNine: "16:9"
        case .square: "1:1"
        }
    }

    /// Portrait width / height ratio (e.g. 4:3 vertical photo is 3/4 = 0.75).
    public var portraitWidthOverHeight: CGFloat {
        switch self {
        case .fourThree: 3.0 / 4.0
        case .threeTwo: 2.0 / 3.0
        case .sixteenNine: 9.0 / 16.0
        case .square: 1.0
        }
    }

    public var photoCropAspect: PhotoCropAspectRatio {
        switch self {
        case .fourThree: .original
        case .threeTwo: .ratio3x2
        case .sixteenNine: .ratio9x16
        case .square: .ratio1x1
        }
    }
}

/// Flash mode for still capture.
public enum CameraFlashMode: String, CaseIterable, Identifiable, Sendable {
    case auto
    case on
    case off

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: "自动"
        case .on: "开启"
        case .off: "关闭"
        }
    }

    public var systemImage: String {
        switch self {
        case .auto: "bolt.badge.automatic"
        case .on: "bolt.fill"
        case .off: "bolt.slash"
        }
    }

    public var next: CameraFlashMode {
        switch self {
        case .auto: .on
        case .on: .off
        case .off: .auto
        }
    }
}

/// Preset category tab in the camera's live preset drawer.
public enum CameraPresetCategory: String, CaseIterable, Identifiable, Sendable {
    case builtIn
    case user

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .builtIn: "微影胶片"
        case .user: "我的预设"
        }
    }
}

/// Active Pro-mode manual adjustment parameter.
public enum CameraProParameter: String, CaseIterable, Identifiable, Sendable {
    case ev
    case iso
    case shutter
    case whiteBalance
    case focus

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .ev: "EV"
        case .iso: "ISO"
        case .shutter: "快门"
        case .whiteBalance: "色温"
        case .focus: "对焦"
        }
    }
}

/// Preset lens zoom stop shown in the viewfinder lens strip.
public struct CameraZoomPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let displayFactor: CGFloat
    public let deviceZoomFactor: CGFloat

    public init(id: String, label: String, displayFactor: CGFloat, deviceZoomFactor: CGFloat) {
        self.id = id
        self.label = label
        self.displayFactor = displayFactor
        self.deviceZoomFactor = deviceZoomFactor
    }
}

/// Simulated / depth-assisted portrait aperture stops (when device supports depth data delivery).
public enum CameraApertureStop: Double, CaseIterable, Identifiable, Sendable {
    case f1_4 = 1.4
    case f1_8 = 1.8
    case f2_0 = 2.0
    case f2_8 = 2.8
    case f4_0 = 4.0
    case f5_6 = 5.6
    case f8_0 = 8.0

    public var id: Double { rawValue }

    public var label: String {
        String(format: "f/%.1f", rawValue)
    }
}

/// Live telemetry readout from the active camera device.
public struct CameraTelemetry: Equatable, Sendable {
    public var iso: Float = 100
    public var shutterSeconds: Double = 1.0 / 120.0
    public var lensAperture: Float = 1.78
    public var whiteBalanceKelvin: Double = 5200
    public var lensPosition: Float = 0.5
    public var evBias: Float = 0

    public var formattedShutter: String {
        guard shutterSeconds > 0 else { return "AUTO" }
        if shutterSeconds >= 0.5 {
            return String(format: "%.1f\"", shutterSeconds)
        }
        let denom = max(1, Int((1.0 / shutterSeconds).rounded()))
        return "1/\(denom)s"
    }

    public var formattedAperture: String {
        guard lensAperture > 0 else { return "f/1.8" }
        return String(format: "f/%.1f", lensAperture)
    }
}

/// Result returned after a capture is saved to Photos and indexed into a Veyo project.
public struct CameraLastCapture: Identifiable, Sendable {
    public let id: UUID
    public let projectID: UUID
    public let entryID: UUID
    public let localIdentifier: String
    public let filename: String
    public let formatLabel: String

    public init(
        id: UUID = UUID(),
        projectID: UUID,
        entryID: UUID,
        localIdentifier: String,
        filename: String,
        formatLabel: String
    ) {
        self.id = id
        self.projectID = projectID
        self.entryID = entryID
        self.localIdentifier = localIdentifier
        self.filename = filename
        self.formatLabel = formatLabel
    }
}

/// Real-time one-tap beauty and face-slimming configuration.
public struct CameraBeautySettings: Equatable, Sendable {
    public var isBeautyEnabled: Bool = false
    public var beautyIntensity: Double = 0.62
    public var isFaceSlimEnabled: Bool = false
    public var faceSlimIntensity: Double = 0.55

    public init(
        isBeautyEnabled: Bool = false,
        beautyIntensity: Double = 0.62,
        isFaceSlimEnabled: Bool = false,
        faceSlimIntensity: Double = 0.55
    ) {
        self.isBeautyEnabled = isBeautyEnabled
        self.beautyIntensity = beautyIntensity
        self.isFaceSlimEnabled = isFaceSlimEnabled
        self.faceSlimIntensity = faceSlimIntensity
    }

    public var isActive: Bool {
        (isBeautyEnabled && beautyIntensity > 0.01) || (isFaceSlimEnabled && faceSlimIntensity > 0.01)
    }
}

/// Temporally smoothed primary face landmarks and pose-adaptive weights in normalized bottom-left CIImage space (0...1).
public struct CameraTrackedFaceGeometry: Equatable, Sendable {
    public var faceRect: CGRect
    public var faceCenter: CGPoint
    public var leftCheekAnchor: CGPoint
    public var rightCheekAnchor: CGPoint
    public var leftJawAnchor: CGPoint
    public var rightJawAnchor: CGPoint
    public var chinPoint: CGPoint
    public var yawRadians: Double
    public var pitchRadians: Double
    public var rollRadians: Double
    public var leftSideWeight: CGFloat
    public var rightSideWeight: CGFloat
    public var timestamp: TimeInterval

    public init(
        faceRect: CGRect,
        faceCenter: CGPoint,
        leftCheekAnchor: CGPoint,
        rightCheekAnchor: CGPoint,
        leftJawAnchor: CGPoint,
        rightJawAnchor: CGPoint,
        chinPoint: CGPoint,
        yawRadians: Double = 0,
        pitchRadians: Double = 0,
        rollRadians: Double = 0,
        leftSideWeight: CGFloat = 1.0,
        rightSideWeight: CGFloat = 1.0,
        timestamp: TimeInterval
    ) {
        self.faceRect = faceRect
        self.faceCenter = faceCenter
        self.leftCheekAnchor = leftCheekAnchor
        self.rightCheekAnchor = rightCheekAnchor
        self.leftJawAnchor = leftJawAnchor
        self.rightJawAnchor = rightJawAnchor
        self.chinPoint = chinPoint
        self.yawRadians = yawRadians
        self.pitchRadians = pitchRadians
        self.rollRadians = rollRadians
        self.leftSideWeight = leftSideWeight
        self.rightSideWeight = rightSideWeight
        self.timestamp = timestamp
    }
}
