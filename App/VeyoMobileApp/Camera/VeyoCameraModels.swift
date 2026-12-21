import CoreGraphics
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
    case auto = 0.0
    case f1_4 = 1.4
    case f1_8 = 1.8
    case f2_0 = 2.0
    case f2_8 = 2.8
    case f4_0 = 4.0
    case f5_6 = 5.6
    case f8_0 = 8.0

    public var id: Double { rawValue }

    public var isAuto: Bool {
        self == .auto
    }

    public var numericStop: Double? {
        self == .auto ? nil : rawValue
    }

    public var label: String {
        switch self {
        case .auto: "自动"
        default: String(format: "f/%.1f", rawValue)
        }
    }

    public var compactLabel: String {
        switch self {
        case .auto: "自动"
        default: String(format: "%.1f", rawValue)
        }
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

/// Curated one-tap portrait beauty styles inspired by modern Chinese social portrait aesthetics.
public enum CameraBeautyLook: String, CaseIterable, Identifiable, Sendable {
    case clearGlow
    case porcelainFair
    case oxygenCool
    case cinemaHD

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .clearGlow: "清透感"
        case .porcelainFair: "白皙"
        case .oxygenCool: "氧气冷白"
        case .cinemaHD: "电影HD"
        }
    }

    public var subtitle: String {
        switch self {
        case .clearGlow: "日常伪素颜"
        case .porcelainFair: "冷白奶油肌"
        case .oxygenCool: "韩系清冷感"
        case .cinemaHD: "高级骨相光"
        }
    }

    /// Accent swatch RGB (0...1) for the style card preview indicator.
    public var swatchRGB: (Double, Double, Double) {
        switch self {
        case .clearGlow: (0.98, 0.78, 0.76)
        case .porcelainFair: (0.99, 0.62, 0.68)
        case .oxygenCool: (0.82, 0.90, 0.98)
        case .cinemaHD: (0.86, 0.76, 0.66)
        }
    }

    /// Calibrated per-look recipe multipliers (scaled by `masterIntensity` and individual toggles).
    public var recipe: CameraBeautyRecipe {
        switch self {
        case .clearGlow:
            return CameraBeautyRecipe(
                smoothStrength: 0.64,
                deYellowCoolShift: 0.60,
                fairnessLift: 0.54,
                blushStrength: 0.36,
                blushRGB: (0.98, 0.54, 0.58),
                lipStrength: 0.46,
                lipRGB: (0.94, 0.38, 0.42),
                eyeBrightenStrength: 0.60,
                underEyeLiftStrength: 0.56,
                faceSlimStrength: 0.54,
                eyeEnlargeStrength: 0.13,
                microContrast: 0.14
            )
        case .porcelainFair:
            return CameraBeautyRecipe(
                smoothStrength: 0.80,
                deYellowCoolShift: 0.78,
                fairnessLift: 0.74,
                blushStrength: 0.48,
                blushRGB: (0.99, 0.52, 0.62),
                lipStrength: 0.66,
                lipRGB: (0.92, 0.24, 0.36),
                eyeBrightenStrength: 0.66,
                underEyeLiftStrength: 0.68,
                faceSlimStrength: 0.62,
                eyeEnlargeStrength: 0.16,
                microContrast: 0.08
            )
        case .oxygenCool:
            return CameraBeautyRecipe(
                smoothStrength: 0.68,
                deYellowCoolShift: 0.86,
                fairnessLift: 0.66,
                blushStrength: 0.28,
                blushRGB: (0.96, 0.58, 0.68),
                lipStrength: 0.40,
                lipRGB: (0.86, 0.38, 0.48),
                eyeBrightenStrength: 0.62,
                underEyeLiftStrength: 0.62,
                faceSlimStrength: 0.56,
                eyeEnlargeStrength: 0.11,
                microContrast: 0.12
            )
        case .cinemaHD:
            return CameraBeautyRecipe(
                smoothStrength: 0.38,
                deYellowCoolShift: 0.36,
                fairnessLift: 0.30,
                blushStrength: 0.22,
                blushRGB: (0.92, 0.52, 0.52),
                lipStrength: 0.34,
                lipRGB: (0.82, 0.34, 0.38),
                eyeBrightenStrength: 0.72,
                underEyeLiftStrength: 0.50,
                faceSlimStrength: 0.44,
                eyeEnlargeStrength: 0.08,
                microContrast: 0.28
            )
        }
    }
}

/// Calibrated numeric recipe for a portrait beauty style (designed for on-device ablation & fine-tuning).
public struct CameraBeautyRecipe: Equatable, Sendable {
    public var smoothStrength: Double
    public var deYellowCoolShift: Double
    public var fairnessLift: Double
    public var blushStrength: Double
    public var blushRGB: (Double, Double, Double)
    public var lipStrength: Double
    public var lipRGB: (Double, Double, Double)
    public var eyeBrightenStrength: Double
    public var underEyeLiftStrength: Double
    public var faceSlimStrength: Double
    public var eyeEnlargeStrength: Double
    public var microContrast: Double

    public static func == (lhs: CameraBeautyRecipe, rhs: CameraBeautyRecipe) -> Bool {
        lhs.smoothStrength == rhs.smoothStrength
            && lhs.deYellowCoolShift == rhs.deYellowCoolShift
            && lhs.fairnessLift == rhs.fairnessLift
            && lhs.blushStrength == rhs.blushStrength
            && lhs.blushRGB.0 == rhs.blushRGB.0
            && lhs.blushRGB.1 == rhs.blushRGB.1
            && lhs.blushRGB.2 == rhs.blushRGB.2
            && lhs.lipStrength == rhs.lipStrength
            && lhs.lipRGB.0 == rhs.lipRGB.0
            && lhs.lipRGB.1 == rhs.lipRGB.1
            && lhs.lipRGB.2 == rhs.lipRGB.2
            && lhs.eyeBrightenStrength == rhs.eyeBrightenStrength
            && lhs.underEyeLiftStrength == rhs.underEyeLiftStrength
            && lhs.faceSlimStrength == rhs.faceSlimStrength
            && lhs.eyeEnlargeStrength == rhs.eyeEnlargeStrength
            && lhs.microContrast == rhs.microContrast
    }
}

/// Real-time one-tap beauty, micro-makeup, and face-slimming configuration.
public struct CameraBeautySettings: Equatable, Sendable {
    public var selectedLook: CameraBeautyLook? = nil
    public var masterIntensity: Double = 0.78
    public var isBeautyEnabled: Bool = false
    public var beautyIntensity: Double = 0.65
    public var isMakeupEnabled: Bool = false
    public var makeupIntensity: Double = 0.62
    public var isFaceSlimEnabled: Bool = false
    public var faceSlimIntensity: Double = 0.55

    public init(
        selectedLook: CameraBeautyLook? = nil,
        masterIntensity: Double = 0.78,
        isBeautyEnabled: Bool = false,
        beautyIntensity: Double = 0.65,
        isMakeupEnabled: Bool = false,
        makeupIntensity: Double = 0.62,
        isFaceSlimEnabled: Bool = false,
        faceSlimIntensity: Double = 0.55
    ) {
        self.selectedLook = selectedLook
        self.masterIntensity = masterIntensity
        self.isBeautyEnabled = isBeautyEnabled
        self.beautyIntensity = beautyIntensity
        self.isMakeupEnabled = isMakeupEnabled
        self.makeupIntensity = makeupIntensity
        self.isFaceSlimEnabled = isFaceSlimEnabled
        self.faceSlimIntensity = faceSlimIntensity
    }

    public var effectiveRecipe: CameraBeautyRecipe {
        (selectedLook ?? .clearGlow).recipe
    }

    public var isActive: Bool {
        let scale = selectedLook != nil ? masterIntensity : 1.0
        guard scale > 0.01 else { return false }
        return (isBeautyEnabled && beautyIntensity > 0.01)
            || (isMakeupEnabled && makeupIntensity > 0.01)
            || (isFaceSlimEnabled && faceSlimIntensity > 0.01)
    }
}

/// Temporally smoothed primary face 76-point landmarks and pose-adaptive weights in normalized bottom-left CIImage space (0...1).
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

    // Micro-makeup & eye-brightening anchors
    public var leftEyeCenter: CGPoint
    public var rightEyeCenter: CGPoint
    public var eyeRadius: CGFloat
    public var leftBlushCenter: CGPoint
    public var rightBlushCenter: CGPoint
    public var mouthCenter: CGPoint
    public var mouthWidth: CGFloat
    public var mouthHeight: CGFloat
    public var outerLipPoints: [CGPoint]
    public var innerLipPoints: [CGPoint]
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
        leftEyeCenter: CGPoint = .zero,
        rightEyeCenter: CGPoint = .zero,
        eyeRadius: CGFloat = 0.04,
        leftBlushCenter: CGPoint = .zero,
        rightBlushCenter: CGPoint = .zero,
        mouthCenter: CGPoint = .zero,
        mouthWidth: CGFloat = 0.12,
        mouthHeight: CGFloat = 0.04,
        outerLipPoints: [CGPoint] = [],
        innerLipPoints: [CGPoint] = [],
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
        self.leftEyeCenter = leftEyeCenter
        self.rightEyeCenter = rightEyeCenter
        self.eyeRadius = eyeRadius
        self.leftBlushCenter = leftBlushCenter
        self.rightBlushCenter = rightBlushCenter
        self.mouthCenter = mouthCenter
        self.mouthWidth = mouthWidth
        self.mouthHeight = mouthHeight
        self.outerLipPoints = outerLipPoints
        self.innerLipPoints = innerLipPoints
        self.timestamp = timestamp
    }
}
