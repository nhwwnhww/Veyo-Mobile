import Foundation
import VeyoMobileCore

/// Calibrated PTLens distortion, radial vignetting, and lateral chromatic aberration coefficients
/// at a specific focal length (in mm).
public struct LensOpticalCalibrationPoint: Equatable, Hashable, Sendable {
    public let focalLengthMM: Double
    /// PTLens distortion coefficients `(a, b, c)` with `d = 1 - a - b - c`.
    public let distortionA: Double
    public let distortionB: Double
    public let distortionC: Double
    /// Radial vignetting correction polynomial `(k1, k2, k3)` where `gain = 1 / (1 + k1*r^2 + k2*r^4 + k3*r^6)`.
    public let vignetteK1: Double
    public let vignetteK2: Double
    public let vignetteK3: Double
    /// Lateral chromatic aberration radial scale factors for Red and Blue channels relative to Green.
    public let tcaRedScale: Double
    public let tcaBlueScale: Double

    public static let identity = LensOpticalCalibrationPoint(
        focalLengthMM: 50,
        distortionA: 0,
        distortionB: 0,
        distortionC: 0,
        vignetteK1: 0,
        vignetteK2: 0,
        vignetteK3: 0,
        tcaRedScale: 1.0,
        tcaBlueScale: 1.0
    )

    public init(
        focalLengthMM: Double,
        distortionA: Double = 0,
        distortionB: Double = 0,
        distortionC: Double = 0,
        vignetteK1: Double = 0,
        vignetteK2: Double = 0,
        vignetteK3: Double = 0,
        tcaRedScale: Double = 1.0,
        tcaBlueScale: Double = 1.0
    ) {
        self.focalLengthMM = focalLengthMM
        self.distortionA = distortionA
        self.distortionB = distortionB
        self.distortionC = distortionC
        self.vignetteK1 = vignetteK1
        self.vignetteK2 = vignetteK2
        self.vignetteK3 = vignetteK3
        self.tcaRedScale = tcaRedScale
        self.tcaBlueScale = tcaBlueScale
    }
}

/// A built-in optical lens profile (based on Lensfun open-source calibration models).
public struct PhotoLensProfile: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let brand: String
    public let displayName: String
    /// Lowercased matching tokens that must all appear in normalized EXIF lens string for auto-match.
    public let matchPatterns: [[String]]
    public let calibrationPoints: [LensOpticalCalibrationPoint]

    public init(
        id: String,
        brand: String,
        displayName: String,
        matchPatterns: [[String]],
        calibrationPoints: [LensOpticalCalibrationPoint]
    ) {
        self.id = id
        self.brand = brand
        self.displayName = displayName
        self.matchPatterns = matchPatterns
        self.calibrationPoints = calibrationPoints.sorted { $0.focalLengthMM < $1.focalLengthMM }
    }

    /// Interpolates optical coefficients for the photo's focal length (or returns nearest endpoint).
    public func coefficients(forFocalLengthMM focalLength: Double?) -> LensOpticalCalibrationPoint {
        guard let first = calibrationPoints.first else { return .identity }
        guard calibrationPoints.count > 1, let fl = focalLength, fl > 0 else { return first }
        if fl <= first.focalLengthMM { return first }
        guard let last = calibrationPoints.last else { return first }
        if fl >= last.focalLengthMM { return last }

        for i in 0..<(calibrationPoints.count - 1) {
            let lo = calibrationPoints[i]
            let hi = calibrationPoints[i + 1]
            if fl >= lo.focalLengthMM && fl <= hi.focalLengthMM {
                let span = max(0.001, hi.focalLengthMM - lo.focalLengthMM)
                let t = (fl - lo.focalLengthMM) / span
                return LensOpticalCalibrationPoint(
                    focalLengthMM: fl,
                    distortionA: lerp(lo.distortionA, hi.distortionA, t),
                    distortionB: lerp(lo.distortionB, hi.distortionB, t),
                    distortionC: lerp(lo.distortionC, hi.distortionC, t),
                    vignetteK1: lerp(lo.vignetteK1, hi.vignetteK1, t),
                    vignetteK2: lerp(lo.vignetteK2, hi.vignetteK2, t),
                    vignetteK3: lerp(lo.vignetteK3, hi.vignetteK3, t),
                    tcaRedScale: lerp(lo.tcaRedScale, hi.tcaRedScale, t),
                    tcaBlueScale: lerp(lo.tcaBlueScale, hi.tcaBlueScale, t)
                )
            }
        }
        return first
    }

    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}

/// How the active lens correction profile was matched for the current photo.
public enum LensProfileMatchSource: Equatable, Sendable {
    case embeddedRAW
    case autoDatabase
    case manualDatabase
    case unmatched

    public var badgeText: String {
        switch self {
        case .embeddedRAW: return "原厂内嵌配置"
        case .autoDatabase: return "自动匹配配置"
        case .manualDatabase: return "手动选择配置"
        case .unmatched: return "未匹配预设"
        }
    }
}

public struct ResolvedLensProfile: Equatable, Sendable {
    public let source: LensProfileMatchSource
    public let profile: PhotoLensProfile?
    public let coefficients: LensOpticalCalibrationPoint

    /// When true, Apple's CIRAWFilter already applied the camera/lens manufacturer's embedded profile.
    public var usesEmbeddedRAWProfile: Bool {
        source == .embeddedRAW
    }
}

/// Curated offline optical calibration database (Canon RF/EF, Tamron, Sigma, Sony FE, Nikon Z, Fujifilm XF, iPhone).
public enum PhotoLensProfileDatabase {
    public static let allProfiles: [PhotoLensProfile] = [
        // MARK: Canon RF
        PhotoLensProfile(
            id: "canon.rf.24-70.f28",
            brand: "Canon RF",
            displayName: "Canon RF 24-70mm F2.8 L IS USM",
            matchPatterns: [["rf", "24-70", "2.8"], ["rf24-70"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.008, distortionB: -0.044, distortionC: 0.0, vignetteK1: -0.48, vignetteK2: 0.16, vignetteK3: -0.05, tcaRedScale: 1.00055, tcaBlueScale: 0.99965),
                LensOpticalCalibrationPoint(focalLengthMM: 35, distortionA: 0.002, distortionB: -0.008, distortionC: 0.0, vignetteK1: -0.32, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 1.00025, tcaBlueScale: 0.99985),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.009, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99990, tcaBlueScale: 1.00010),
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: 0.015, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 0.99980, tcaBlueScale: 1.00020)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.15-35.f28",
            brand: "Canon RF",
            displayName: "Canon RF 15-35mm F2.8 L IS USM",
            matchPatterns: [["rf", "15-35"], ["rf15-35"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 15, distortionA: 0.012, distortionB: -0.058, distortionC: 0.0, vignetteK1: -0.58, vignetteK2: 0.22, vignetteK3: -0.06, tcaRedScale: 1.00080, tcaBlueScale: 0.99945),
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.004, distortionB: -0.018, distortionC: 0.0, vignetteK1: -0.36, vignetteK2: 0.10, vignetteK3: 0.0, tcaRedScale: 1.00030, tcaBlueScale: 0.99980),
                LensOpticalCalibrationPoint(focalLengthMM: 35, distortionA: 0.0, distortionB: 0.006, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99995, tcaBlueScale: 1.00005)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.24-105.f4",
            brand: "Canon RF",
            displayName: "Canon RF 24-105mm F4 L IS USM",
            matchPatterns: [["rf", "24-105", "f4"], ["rf24-105", "f4"], ["rf", "24-105", "4"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.010, distortionB: -0.054, distortionC: 0.0, vignetteK1: -0.52, vignetteK2: 0.18, vignetteK3: -0.05, tcaRedScale: 1.00065, tcaBlueScale: 0.99955),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.011, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99995, tcaBlueScale: 1.00010),
                LensOpticalCalibrationPoint(focalLengthMM: 105, distortionA: 0.0, distortionB: 0.018, distortionC: 0.0, vignetteK1: -0.34, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 0.99980, tcaBlueScale: 1.00025)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.28-70.f2",
            brand: "Canon RF",
            displayName: "Canon RF 28-70mm F2 L USM",
            matchPatterns: [["rf", "28-70", "f2"], ["rf28-70"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 28, distortionA: 0.006, distortionB: -0.032, distortionC: 0.0, vignetteK1: -0.46, vignetteK2: 0.15, vignetteK3: -0.04, tcaRedScale: 1.00040, tcaBlueScale: 0.99975),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.008, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 0.99995, tcaBlueScale: 1.00005),
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: 0.014, distortionC: 0.0, vignetteK1: -0.32, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 0.99985, tcaBlueScale: 1.00015)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.70-200.f28",
            brand: "Canon RF",
            displayName: "Canon RF 70-200mm F2.8 L IS USM",
            matchPatterns: [["rf", "70-200", "2.8"], ["rf70-200"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: -0.006, distortionC: 0.0, vignetteK1: -0.26, vignetteK2: 0.05, vignetteK3: 0.0, tcaRedScale: 1.00015, tcaBlueScale: 0.99990),
                LensOpticalCalibrationPoint(focalLengthMM: 135, distortionA: 0.0, distortionB: 0.012, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99990, tcaBlueScale: 1.00010),
                LensOpticalCalibrationPoint(focalLengthMM: 200, distortionA: 0.0, distortionB: 0.018, distortionC: 0.0, vignetteK1: -0.32, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 0.99985, tcaBlueScale: 1.00018)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.35.f18",
            brand: "Canon RF",
            displayName: "Canon RF 35mm F1.8 Macro IS STM",
            matchPatterns: [["rf", "35mm", "1.8"], ["rf35mm"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 35, distortionA: 0.005, distortionB: -0.026, distortionC: 0.0, vignetteK1: -0.42, vignetteK2: 0.14, vignetteK3: -0.03, tcaRedScale: 1.00035, tcaBlueScale: 0.99975)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.50.f12",
            brand: "Canon RF",
            displayName: "Canon RF 50mm F1.2 L USM",
            matchPatterns: [["rf", "50mm", "1.2"], ["rf50mm", "1.2"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: -0.007, distortionC: 0.0, vignetteK1: -0.44, vignetteK2: 0.14, vignetteK3: -0.03, tcaRedScale: 1.00015, tcaBlueScale: 0.99990)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.50.f18",
            brand: "Canon RF",
            displayName: "Canon RF 50mm F1.8 STM",
            matchPatterns: [["rf", "50mm", "1.8"], ["rf50mm", "1.8"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.002, distortionB: -0.015, distortionC: 0.0, vignetteK1: -0.46, vignetteK2: 0.16, vignetteK3: -0.04, tcaRedScale: 1.00030, tcaBlueScale: 0.99980)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.85.f12",
            brand: "Canon RF",
            displayName: "Canon RF 85mm F1.2 L USM",
            matchPatterns: [["rf", "85mm", "1.2"], ["rf85mm", "1.2"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 85, distortionA: 0.0, distortionB: 0.006, distortionC: 0.0, vignetteK1: -0.36, vignetteK2: 0.10, vignetteK3: 0.0, tcaRedScale: 1.00010, tcaBlueScale: 0.99992)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.135.f18",
            brand: "Canon RF",
            displayName: "Canon RF 135mm F1.8 L IS USM",
            matchPatterns: [["rf", "135mm", "1.8"], ["rf135mm"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 135, distortionA: 0.0, distortionB: 0.008, distortionC: 0.0, vignetteK1: -0.32, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 1.00008, tcaBlueScale: 0.99995)
            ]
        ),
        PhotoLensProfile(
            id: "canon.rf.100-500",
            brand: "Canon RF",
            displayName: "Canon RF 100-500mm F4.5-7.1 L IS USM",
            matchPatterns: [["rf", "100-500"], ["rf100-500"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 100, distortionA: 0.0, distortionB: 0.008, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 1.00012, tcaBlueScale: 0.99992),
                LensOpticalCalibrationPoint(focalLengthMM: 300, distortionA: 0.0, distortionB: 0.014, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 0.99990, tcaBlueScale: 1.00012),
                LensOpticalCalibrationPoint(focalLengthMM: 500, distortionA: 0.0, distortionB: 0.016, distortionC: 0.0, vignetteK1: -0.32, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 0.99985, tcaBlueScale: 1.00015)
            ]
        ),

        // MARK: Canon EF
        PhotoLensProfile(
            id: "canon.ef.135.f2",
            brand: "Canon EF",
            displayName: "Canon EF 135mm f/2L USM",
            matchPatterns: [["ef", "135mm", "2"], ["ef135mm"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 135, distortionA: 0.0, distortionB: 0.005, distortionC: 0.0, vignetteK1: -0.34, vignetteK2: 0.09, vignetteK3: 0.0, tcaRedScale: 1.00020, tcaBlueScale: 0.99985)
            ]
        ),
        PhotoLensProfile(
            id: "canon.ef.24-70.f28ii",
            brand: "Canon EF",
            displayName: "Canon EF 24-70mm f/2.8L II USM",
            matchPatterns: [["ef", "24-70", "2.8"], ["ef24-70"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.006, distortionB: -0.032, distortionC: 0.0, vignetteK1: -0.44, vignetteK2: 0.14, vignetteK3: -0.03, tcaRedScale: 1.00045, tcaBlueScale: 0.99965),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.007, distortionC: 0.0, vignetteK1: -0.26, vignetteK2: 0.05, vignetteK3: 0.0, tcaRedScale: 0.99995, tcaBlueScale: 1.00008),
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: 0.012, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99988, tcaBlueScale: 1.00015)
            ]
        ),
        PhotoLensProfile(
            id: "canon.ef.70-200.f28",
            brand: "Canon EF",
            displayName: "Canon EF 70-200mm f/2.8L IS USM",
            matchPatterns: [["ef", "70-200", "2.8"], ["ef70-200"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: -0.008, distortionC: 0.0, vignetteK1: -0.24, vignetteK2: 0.04, vignetteK3: 0.0, tcaRedScale: 1.00015, tcaBlueScale: 0.99990),
                LensOpticalCalibrationPoint(focalLengthMM: 200, distortionA: 0.0, distortionB: 0.015, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 0.99985, tcaBlueScale: 1.00015)
            ]
        ),

        // MARK: Tamron & Sigma
        PhotoLensProfile(
            id: "tamron.150-500",
            brand: "Tamron / Sigma",
            displayName: "Tamron 150-500mm F/5-6.7 Di III VC VXD",
            matchPatterns: [["150-500"], ["tamron", "150-500"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 150, distortionA: 0.0, distortionB: 0.010, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 1.00025, tcaBlueScale: 0.99980),
                LensOpticalCalibrationPoint(focalLengthMM: 300, distortionA: 0.0, distortionB: 0.016, distortionC: 0.0, vignetteK1: -0.34, vignetteK2: 0.09, vignetteK3: 0.0, tcaRedScale: 0.99988, tcaBlueScale: 1.00018),
                LensOpticalCalibrationPoint(focalLengthMM: 500, distortionA: 0.0, distortionB: 0.018, distortionC: 0.0, vignetteK1: -0.38, vignetteK2: 0.11, vignetteK3: -0.02, tcaRedScale: 0.99980, tcaBlueScale: 1.00022)
            ]
        ),
        PhotoLensProfile(
            id: "sigma.150-600",
            brand: "Tamron / Sigma",
            displayName: "Sigma 150-600mm F5-6.3 DG OS HSM",
            matchPatterns: [["150-600"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 150, distortionA: 0.0, distortionB: 0.008, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 1.00022, tcaBlueScale: 0.99982),
                LensOpticalCalibrationPoint(focalLengthMM: 400, distortionA: 0.0, distortionB: 0.015, distortionC: 0.0, vignetteK1: -0.34, vignetteK2: 0.09, vignetteK3: 0.0, tcaRedScale: 0.99988, tcaBlueScale: 1.00016),
                LensOpticalCalibrationPoint(focalLengthMM: 600, distortionA: 0.0, distortionB: 0.017, distortionC: 0.0, vignetteK1: -0.38, vignetteK2: 0.10, vignetteK3: 0.0, tcaRedScale: 0.99982, tcaBlueScale: 1.00022)
            ]
        ),
        PhotoLensProfile(
            id: "sigma.24-70.dgdn",
            brand: "Tamron / Sigma",
            displayName: "Sigma 24-70mm F2.8 DG DN | Art",
            matchPatterns: [["sigma", "24-70"], ["24-70", "dg dn"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.007, distortionB: -0.038, distortionC: 0.0, vignetteK1: -0.46, vignetteK2: 0.15, vignetteK3: -0.04, tcaRedScale: 1.00045, tcaBlueScale: 0.99968),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.009, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99992, tcaBlueScale: 1.00010),
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: 0.014, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 0.99985, tcaBlueScale: 1.00018)
            ]
        ),
        PhotoLensProfile(
            id: "tamron.28-75.g2",
            brand: "Tamron / Sigma",
            displayName: "Tamron 28-75mm F/2.8 Di III VXD G2",
            matchPatterns: [["28-75", "2.8"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 28, distortionA: 0.005, distortionB: -0.030, distortionC: 0.0, vignetteK1: -0.42, vignetteK2: 0.13, vignetteK3: -0.03, tcaRedScale: 1.00040, tcaBlueScale: 0.99972),
                LensOpticalCalibrationPoint(focalLengthMM: 75, distortionA: 0.0, distortionB: 0.014, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99988, tcaBlueScale: 1.00014)
            ]
        ),

        // MARK: Sony FE
        PhotoLensProfile(
            id: "sony.fe.24-70.gm2",
            brand: "Sony FE",
            displayName: "Sony FE 24-70mm F2.8 GM II",
            matchPatterns: [["fe", "24-70", "2.8"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.008, distortionB: -0.042, distortionC: 0.0, vignetteK1: -0.46, vignetteK2: 0.15, vignetteK3: -0.04, tcaRedScale: 1.00048, tcaBlueScale: 0.99968),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.008, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99995, tcaBlueScale: 1.00008),
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: 0.013, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.07, vignetteK3: 0.0, tcaRedScale: 0.99988, tcaBlueScale: 1.00015)
            ]
        ),
        PhotoLensProfile(
            id: "sony.fe.35.f14gm",
            brand: "Sony FE",
            displayName: "Sony FE 35mm F1.4 GM",
            matchPatterns: [["fe", "35mm", "1.4"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 35, distortionA: 0.003, distortionB: -0.018, distortionC: 0.0, vignetteK1: -0.40, vignetteK2: 0.12, vignetteK3: -0.02, tcaRedScale: 1.00025, tcaBlueScale: 0.99982)
            ]
        ),
        PhotoLensProfile(
            id: "sony.fe.50.f12gm",
            brand: "Sony FE",
            displayName: "Sony FE 50mm F1.2 GM",
            matchPatterns: [["fe", "50mm", "1.2"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: -0.006, distortionC: 0.0, vignetteK1: -0.42, vignetteK2: 0.13, vignetteK3: -0.02, tcaRedScale: 1.00012, tcaBlueScale: 0.99992)
            ]
        ),

        // MARK: Nikon Z
        PhotoLensProfile(
            id: "nikon.z.24-70.f28s",
            brand: "Nikon Z",
            displayName: "NIKKOR Z 24-70mm f/2.8 S",
            matchPatterns: [["z", "24-70", "2.8"], ["nikkor z", "24-70"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.006, distortionB: -0.034, distortionC: 0.0, vignetteK1: -0.44, vignetteK2: 0.14, vignetteK3: -0.03, tcaRedScale: 1.00042, tcaBlueScale: 0.99970),
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: 0.007, distortionC: 0.0, vignetteK1: -0.26, vignetteK2: 0.05, vignetteK3: 0.0, tcaRedScale: 0.99995, tcaBlueScale: 1.00006),
                LensOpticalCalibrationPoint(focalLengthMM: 70, distortionA: 0.0, distortionB: 0.012, distortionC: 0.0, vignetteK1: -0.28, vignetteK2: 0.06, vignetteK3: 0.0, tcaRedScale: 0.99990, tcaBlueScale: 1.00012)
            ]
        ),
        PhotoLensProfile(
            id: "nikon.z.50.f18s",
            brand: "Nikon Z",
            displayName: "NIKKOR Z 50mm f/1.8 S",
            matchPatterns: [["z", "50mm", "1.8"], ["nikkor z", "50"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 50, distortionA: 0.0, distortionB: -0.005, distortionC: 0.0, vignetteK1: -0.34, vignetteK2: 0.09, vignetteK3: 0.0, tcaRedScale: 1.00010, tcaBlueScale: 0.99992)
            ]
        ),

        // MARK: Fujifilm XF
        PhotoLensProfile(
            id: "fuji.xf.23.f14",
            brand: "Fujifilm XF",
            displayName: "Fujifilm XF 23mm F1.4 R LM WR",
            matchPatterns: [["xf", "23mm", "1.4"], ["xf23mm"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 23, distortionA: 0.004, distortionB: -0.022, distortionC: 0.0, vignetteK1: -0.38, vignetteK2: 0.11, vignetteK3: 0.0, tcaRedScale: 1.00030, tcaBlueScale: 0.99978)
            ]
        ),
        PhotoLensProfile(
            id: "fuji.xf.35.f14",
            brand: "Fujifilm XF",
            displayName: "Fujifilm XF 35mm F1.4 R",
            matchPatterns: [["xf", "35mm", "1.4"], ["xf35mm"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 35, distortionA: 0.0, distortionB: -0.012, distortionC: 0.0, vignetteK1: -0.34, vignetteK2: 0.09, vignetteK3: 0.0, tcaRedScale: 1.00022, tcaBlueScale: 0.99985)
            ]
        ),

        // MARK: Apple iPhone
        PhotoLensProfile(
            id: "apple.iphone.ultrawide",
            brand: "Apple iPhone",
            displayName: "iPhone 超广角镜头 (13mm)",
            matchPatterns: [["iphone", "ultra wide"], ["iphone", "2.22mm"], ["iphone", "1.54mm"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 13, distortionA: 0.006, distortionB: -0.032, distortionC: 0.0, vignetteK1: -0.30, vignetteK2: 0.08, vignetteK3: 0.0, tcaRedScale: 1.00035, tcaBlueScale: 0.99975)
            ]
        ),
        PhotoLensProfile(
            id: "apple.iphone.main",
            brand: "Apple iPhone",
            displayName: "iPhone 主摄广角镜头 (24mm)",
            matchPatterns: [["iphone", "6.86mm"], ["iphone", "6.765mm"], ["iphone", "wide camera"]],
            calibrationPoints: [
                LensOpticalCalibrationPoint(focalLengthMM: 24, distortionA: 0.0, distortionB: -0.012, distortionC: 0.0, vignetteK1: -0.22, vignetteK2: 0.05, vignetteK3: 0.0, tcaRedScale: 1.00018, tcaBlueScale: 0.99988)
            ]
        )
    ]

    public static var brandOrder: [String] {
        var seen = Set<String>()
        var order: [String] = []
        for p in allProfiles where !seen.contains(p.brand) {
            seen.insert(p.brand)
            order.append(p.brand)
        }
        return order
    }

    public static func profiles(forBrand brand: String) -> [PhotoLensProfile] {
        allProfiles.filter { $0.brand == brand }
    }

    public static func profile(withID id: String) -> PhotoLensProfile? {
        allProfiles.first { $0.id == id }
    }

    /// Resolves the best optical profile for a photo given its EXIF/RAW metadata and user selection.
    public static func resolve(
        metadata: PhotoLensMetadata,
        selectedProfileID: String?
    ) -> ResolvedLensProfile {
        if let selectedProfileID, let manual = profile(withID: selectedProfileID) {
            return ResolvedLensProfile(
                source: .manualDatabase,
                profile: manual,
                coefficients: manual.coefficients(forFocalLengthMM: metadata.focalLengthMM)
            )
        }

        if metadata.hasEmbeddedRAWLensCorrection {
            let dbMatch = autoMatchDatabaseProfile(metadata: metadata)
            return ResolvedLensProfile(
                source: .embeddedRAW,
                profile: dbMatch,
                coefficients: dbMatch?.coefficients(forFocalLengthMM: metadata.focalLengthMM) ?? .identity
            )
        }

        if let dbMatch = autoMatchDatabaseProfile(metadata: metadata) {
            return ResolvedLensProfile(
                source: .autoDatabase,
                profile: dbMatch,
                coefficients: dbMatch.coefficients(forFocalLengthMM: metadata.focalLengthMM)
            )
        }

        return ResolvedLensProfile(
            source: .unmatched,
            profile: nil,
            coefficients: .identity
        )
    }

    private static func autoMatchDatabaseProfile(metadata: PhotoLensMetadata) -> PhotoLensProfile? {
        let combined = [metadata.lensMake, metadata.lensModel, metadata.cameraModel]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        guard !combined.isEmpty else { return nil }

        for profile in allProfiles {
            for tokens in profile.matchPatterns {
                if tokens.allSatisfy({ combined.contains($0) }) {
                    return profile
                }
            }
        }
        return nil
    }
}
