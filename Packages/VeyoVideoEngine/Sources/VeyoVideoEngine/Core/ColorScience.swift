import Foundation
import VeyoMobileCore
import simd

/// Single source of truth for Veyo Mobile video color math.
/// Matches `ColorScience` in macOS `nhwwnhww/Veyo`, extended with `CanonLog2`.
public enum ColorScience {

    // MARK: - Chromaticities (CIE 1931 xy)

    public struct Chromaticity: Sendable, Equatable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct Primaries: Sendable, Equatable {
        public let red: Chromaticity
        public let green: Chromaticity
        public let blue: Chromaticity
        public let white: Chromaticity

        public init(
            red: Chromaticity,
            green: Chromaticity,
            blue: Chromaticity,
            white: Chromaticity
        ) {
            self.red = red
            self.green = green
            self.blue = blue
            self.white = white
        }
    }

    public static let whiteD65 = Chromaticity(x: 0.3127, y: 0.3290)

    public static let rec709Primaries = Primaries(
        red: Chromaticity(x: 0.640, y: 0.330),
        green: Chromaticity(x: 0.300, y: 0.600),
        blue: Chromaticity(x: 0.150, y: 0.060),
        white: whiteD65
    )

    public static let rec2020Primaries = Primaries(
        red: Chromaticity(x: 0.708, y: 0.292),
        green: Chromaticity(x: 0.170, y: 0.797),
        blue: Chromaticity(x: 0.131, y: 0.046),
        white: whiteD65
    )

    public static let displayP3Primaries = Primaries(
        red: Chromaticity(x: 0.680, y: 0.320),
        green: Chromaticity(x: 0.265, y: 0.690),
        blue: Chromaticity(x: 0.150, y: 0.060),
        white: whiteD65
    )

    /// Canon Cinema Gamut (Canon white paper), D65 white.
    public static let cinemaGamutPrimaries = Primaries(
        red: Chromaticity(x: 0.740, y: 0.270),
        green: Chromaticity(x: 0.170, y: 1.140),
        blue: Chromaticity(x: 0.080, y: -0.100),
        white: whiteD65
    )

    // MARK: - Matrices

    /// Normalized primary matrix (RGB -> XYZ), SMPTE RP 177.
    public static func rgbToXYZ(_ p: Primaries) -> simd_double3x3 {
        func xyz(_ c: Chromaticity) -> SIMD3<Double> {
            SIMD3(c.x / c.y, 1.0, (1.0 - c.x - c.y) / c.y)
        }
        let primaryMatrix = simd_double3x3(columns: (xyz(p.red), xyz(p.green), xyz(p.blue)))
        let scale = primaryMatrix.inverse * xyz(p.white)
        return simd_double3x3(columns: (
            primaryMatrix.columns.0 * scale.x,
            primaryMatrix.columns.1 * scale.y,
            primaryMatrix.columns.2 * scale.z
        ))
    }

    /// Linear-light gamut conversion `source -> destination` (both D65 white).
    public static func gamutMatrix(from source: Primaries, to destination: Primaries) -> simd_double3x3 {
        if source == destination {
            return matrix_identity_double3x3
        }
        return rgbToXYZ(destination).inverse * rgbToXYZ(source)
    }

    public static func toFloat3x3(_ m: simd_double3x3) -> simd_float3x3 {
        simd_float3x3(columns: (
            SIMD3<Float>(Float(m.columns.0.x), Float(m.columns.0.y), Float(m.columns.0.z)),
            SIMD3<Float>(Float(m.columns.1.x), Float(m.columns.1.y), Float(m.columns.1.z)),
            SIMD3<Float>(Float(m.columns.2.x), Float(m.columns.2.y), Float(m.columns.2.z))
        ))
    }

    // MARK: - YCbCr

    public struct LumaCoefficients: Sendable, Equatable {
        public let kr: Double
        public let kb: Double
        public var kg: Double { 1.0 - kr - kb }

        public init(kr: Double, kb: Double) {
            self.kr = kr
            self.kb = kb
        }

        public var weights: SIMD3<Double> {
            SIMD3(kr, kg, kb)
        }
    }

    public static let bt601Luma = LumaCoefficients(kr: 0.299, kb: 0.114)
    public static let rec709Luma = LumaCoefficients(kr: 0.2126, kb: 0.0722)
    public static let rec2020Luma = LumaCoefficients(kr: 0.2627, kb: 0.0593)

    /// `(Y', Cb, Cr) -> (R', G', B')` with Y' in `[0, 1]` and Cb/Cr in `[-0.5, 0.5]`.
    public static func ycbcrToRGBMatrix(_ k: LumaCoefficients) -> simd_double3x3 {
        let crToR = 2.0 * (1.0 - k.kr)
        let cbToB = 2.0 * (1.0 - k.kb)
        let cbToG = -(2.0 * k.kb * (1.0 - k.kb)) / k.kg
        let crToG = -(2.0 * k.kr * (1.0 - k.kr)) / k.kg
        return simd_double3x3(rows: [
            SIMD3(1.0, 0.0, crToR),
            SIMD3(1.0, cbToG, crToG),
            SIMD3(1.0, cbToB, 0.0),
        ])
    }

    /// Quantization of an N-bit YCbCr signal stored MSB-aligned in an M-bit Metal unorm texture
    /// (e.g. 10-bit in 16-bit `.r16Unorm`/`.rg16Unorm` or 8-bit in `.r8Unorm`).
    public struct YCbCrQuantization: Sendable, Equatable {
        public let codeScale: Double
        public let lumaOffset: Double
        public let lumaRange: Double
        public let chromaOffset: Double
        public let chromaRange: Double
        public let legalToCodeScale: Double
        public let legalToCodeOffset: Double

        public static func make(bitDepth: Int, storageBitDepth: Int, fullRange: Bool) -> YCbCrQuantization {
            let clampedBitDepth = max(8, min(16, bitDepth))
            let clampedStorage = max(clampedBitDepth, min(16, storageBitDepth))
            let storageMax = Double((1 << clampedStorage) - 1)
            let unusedLowBits = Double(1 << (clampedStorage - clampedBitDepth))
            let maxCode = Double((1 << clampedBitDepth) - 1)
            let step = Double(1 << (clampedBitDepth - 8))
            let chromaCenter = 128.0 * step
            let codeScale = storageMax / unusedLowBits

            if fullRange {
                return YCbCrQuantization(
                    codeScale: codeScale,
                    lumaOffset: 0.0,
                    lumaRange: maxCode,
                    chromaOffset: chromaCenter,
                    chromaRange: maxCode,
                    legalToCodeScale: 1.0,
                    legalToCodeOffset: 0.0
                )
            }
            let blackCode = 16.0 * step
            let lumaSpan = 219.0 * step
            return YCbCrQuantization(
                codeScale: codeScale,
                lumaOffset: blackCode,
                lumaRange: lumaSpan,
                chromaOffset: chromaCenter,
                chromaRange: 224.0 * step,
                legalToCodeScale: lumaSpan / maxCode,
                legalToCodeOffset: blackCode / maxCode
            )
        }
    }

    // MARK: - Canon Log 3 (Canon White Paper)

    public enum CanonLog3 {
        public static let reflectionFactor = 0.9
        public static let linearSlope = 1.9754798
        public static let linearOffset = 0.12512219
        public static let logScale = 0.36726845
        public static let logGain = 14.98325
        public static let logOffsetHigh = 0.12240537
        public static let logOffsetLow = 0.12783901
        public static let linearSegmentBound = 0.014
        public static let lowBreakpoint = 0.097465473
        public static let highBreakpoint = 0.152778907

        public static func decode(_ t: Double) -> Double {
            let x: Double
            if t < lowBreakpoint {
                x = -(pow(10.0, (logOffsetLow - t) / logScale) - 1.0) / logGain
            } else if t <= highBreakpoint {
                x = (t - linearOffset) / linearSlope
            } else {
                x = (pow(10.0, (t - logOffsetHigh) / logScale) - 1.0) / logGain
            }
            return x * reflectionFactor
        }

        public static func encode(_ linear: Double) -> Double {
            let x = linear / reflectionFactor
            if x < -linearSegmentBound {
                return -logScale * log10(-x * logGain + 1.0) + logOffsetLow
            } else if x <= linearSegmentBound {
                return linearSlope * x + linearOffset
            }
            return logScale * log10(x * logGain + 1.0) + logOffsetHigh
        }
    }

    // MARK: - Canon Log 2 (Canon White Paper)

    public enum CanonLog2 {
        public static let reflectionFactor = 0.9
        public static let logScale = 0.24136077
        public static let logGain = 87.099375
        public static let logOffset = 0.092864125

        public static func decode(_ t: Double) -> Double {
            let x: Double
            if t < logOffset {
                x = -(pow(10.0, (logOffset - t) / logScale) - 1.0) / logGain
            } else {
                x = (pow(10.0, (t - logOffset) / logScale) - 1.0) / logGain
            }
            return x * reflectionFactor
        }

        public static func encode(_ linear: Double) -> Double {
            let x = linear / reflectionFactor
            if x < 0.0 {
                return -logScale * log10(1.0 - x * logGain) + logOffset
            }
            return logScale * log10(x * logGain + 1.0) + logOffset
        }
    }

    // MARK: - Highlight Roll-Off & Display Transfers

    public enum SoftHighlightRollOff {
        public static let kneeStart = 0.75
        public static let kneeSpan = 1.0 - kneeStart

        public static func apply(_ linear: Double) -> Double {
            let clamped = max(linear, 0.0)
            guard clamped > kneeStart else { return clamped }
            return kneeStart + kneeSpan * tanh((clamped - kneeStart) / kneeSpan)
        }
    }

    public enum Rec709Transfer {
        public static let alpha = 1.099
        public static let beta = 0.018
        public static let exponent = 0.45
        public static let linearGain = 4.5

        public static func oetf(_ linear: Double) -> Double {
            let l = max(linear, 0.0)
            return l < beta ? linearGain * l : alpha * pow(l, exponent) - (alpha - 1.0)
        }

        public static func inverseOETF(_ encoded: Double) -> Double {
            let e = max(encoded, 0.0)
            return e < linearGain * beta ? e / linearGain : pow((e + (alpha - 1.0)) / alpha, 1.0 / exponent)
        }
    }

    public enum SRGBTransfer {
        public static let alpha = 1.055
        public static let linearThreshold = 0.0031308
        public static let linearGain = 12.92
        public static let gamma = 2.4

        public static func encode(_ linear: Double) -> Double {
            let l = max(linear, 0.0)
            return l <= linearThreshold ? linearGain * l : alpha * pow(l, 1.0 / gamma) - (alpha - 1.0)
        }

        public static func decode(_ encoded: Double) -> Double {
            let e = max(encoded, 0.0)
            return e <= linearThreshold * linearGain ? e / linearGain : pow((e + (alpha - 1.0)) / alpha, gamma)
        }
    }

    // MARK: - CPU Reference Grading & CST

    public static func inputPrimaries(for profile: ColorInputProfile) -> Primaries {
        switch profile {
        case .canonLog3ToRec709, .canonLog2ToRec709:
            cinemaGamutPrimaries
        case .off:
            rec709Primaries
        }
    }

    /// Exact CPU reference of the mobile CST + basic grading pipeline (matching the Metal kernel).
    public static func evaluateGrade(
        rgbPrime: SIMD3<Double>,
        quantization: YCbCrQuantization,
        grade: MobileGradeConfiguration
    ) -> SIMD3<Double> {
        let bypassAll = grade.inputProfile == .off && grade.basic.isDefault
        if bypassAll {
            return rgbPrime
        }

        var linear: SIMD3<Double>
        switch grade.inputProfile {
        case .canonLog3ToRec709:
            let t = rgbPrime * quantization.legalToCodeScale + SIMD3<Double>(repeating: quantization.legalToCodeOffset)
            let raw = SIMD3(
                CanonLog3.decode(t.x),
                CanonLog3.decode(t.y),
                CanonLog3.decode(t.z)
            )
            let matrix = gamutMatrix(from: cinemaGamutPrimaries, to: rec709Primaries)
            linear = clampNonNegative(matrix * raw)

        case .canonLog2ToRec709:
            let t = rgbPrime * quantization.legalToCodeScale + SIMD3<Double>(repeating: quantization.legalToCodeOffset)
            let raw = SIMD3(
                CanonLog2.decode(t.x),
                CanonLog2.decode(t.y),
                CanonLog2.decode(t.z)
            )
            let matrix = gamutMatrix(from: cinemaGamutPrimaries, to: rec709Primaries)
            linear = clampNonNegative(matrix * raw)

        case .off:
            linear = SIMD3(
                Rec709Transfer.inverseOETF(rgbPrime.x),
                Rec709Transfer.inverseOETF(rgbPrime.y),
                Rec709Transfer.inverseOETF(rgbPrime.z)
            )
        }

        if !grade.basic.isDefault {
            linear = applyBasicGrade(linear, basic: grade.basic)
        }

        if grade.inputProfile.isLog && grade.toneMapping == .softRollOff {
            linear = SIMD3(
                SoftHighlightRollOff.apply(linear.x),
                SoftHighlightRollOff.apply(linear.y),
                SoftHighlightRollOff.apply(linear.z)
            )
        }

        return SIMD3(
            Rec709Transfer.oetf(linear.x),
            Rec709Transfer.oetf(linear.y),
            Rec709Transfer.oetf(linear.z)
        )
    }

    public static func applyBasicGrade(_ input: SIMD3<Double>, basic: BasicGradeSettings) -> SIMD3<Double> {
        let lumaW = SIMD3<Double>(0.2126, 0.7152, 0.0722)
        var c = input * exp2(basic.exposure)

        let temp = basic.temperature / 100.0
        let tint = basic.tint / 100.0
        var wb = SIMD3<Double>(
            exp2(temp * 0.45 + tint * 0.20),
            exp2(-tint * 0.25),
            exp2(-temp * 0.45 + tint * 0.20)
        )
        wb /= max(simd_dot(wb, lumaW), 1e-4)
        c *= wb

        let contrast = basic.contrast / 100.0
        if abs(contrast) > 1e-5 {
            let p = exp2(contrast * 0.9)
            c = SIMD3(
                0.18 * pow(max(c.x, 0.0) / 0.18, p),
                0.18 * pow(max(c.y, 0.0) / 0.18, p),
                0.18 * pow(max(c.z, 0.0) / 0.18, p)
            )
        }

        let clampedC = clampNonNegative(c)
        let luma = Swift.max(simd_dot(clampedC, lumaW), 0.0)
        let shadowW = exp(-luma / 0.18)
        let highW = smoothstep(edge0: 0.18, edge1: 1.0, x: luma)
        let shadows = basic.shadows / 100.0
        let highlights = basic.highlights / 100.0
        c *= exp2(shadows * 1.15 * shadowW + highlights * 1.15 * highW)

        let sat = Swift.max(1.0 + basic.saturation / 100.0, 0.0)
        let outLuma = simd_dot(c, lumaW)
        c = simd_mix(SIMD3<Double>(repeating: outLuma), c, SIMD3<Double>(repeating: sat))
        return clampNonNegative(c)
    }

    private static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        let t = min(Swift.max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private static func clampNonNegative(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(Swift.max(v.x, 0.0), Swift.max(v.y, 0.0), Swift.max(v.z, 0.0))
    }
}
