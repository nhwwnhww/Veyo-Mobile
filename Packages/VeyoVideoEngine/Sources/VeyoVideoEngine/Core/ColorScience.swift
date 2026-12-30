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

    // MARK: - Apple Log (Apple Log Profile White Paper, Sept 2023)

    public enum AppleLog {
        public static let r0 = -0.05641088
        public static let rt = 0.01
        public static let c = 47.28711236
        public static let beta = 0.00964052
        public static let gamma = 0.08550479
        public static let delta = 0.69336945
        public static let pt = c * (rt - r0) * (rt - r0)

        public static func decode(_ p: Double) -> Double {
            if p >= pt {
                return pow(2.0, (p - delta) / gamma) - beta
            } else if p >= 0.0 {
                return sqrt(p / c) + r0
            }
            return r0
        }

        public static func encode(_ linear: Double) -> Double {
            if linear >= rt {
                return gamma * log2(linear + beta) + delta
            } else if linear >= r0 {
                return c * (linear - r0) * (linear - r0)
            }
            return 0.0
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

    /// Scene-referred inverse transfer for DJI 10-bit D-Log M (Osmo Action 5 Pro / Action 4 / Pocket 3, Rec.709 gamut).
    public enum DJIDLogM {
        public static func decode(_ encoded: Double) -> Double {
            let x = max(0.0, encoded)
            let toe = 0.092
            if x <= toe {
                return (x / toe) * 0.012
            }
            // Smooth logarithmic expansion mapping D-Log M mid-grey (~0.40) -> 0.18 linear
            let normalized = (x - toe) / (1.0 - toe)
            return 0.012 + (pow(10.0, normalized * 1.95) - 1.0) / (pow(10.0, 1.95) - 1.0) * 1.45
        }
    }

    /// ITU-R BT.2100 HLG (ARIB STD-B67) inverse OETF for DJI 10-bit HLG (Rec.2020 primaries).
    public enum HLGTransfer {
        private static let a = 0.17883277
        private static let b = 0.28466892
        private static let c = 0.55991073

        public static func inverseOETF(_ encoded: Double) -> Double {
            let e = max(0.0, encoded)
            if e <= 0.5 {
                return (e * e) / 3.0
            }
            return (exp((e - c) / a) + b) / 12.0
        }
    }

    // MARK: - CPU Reference Grading & CST

    public static func inputPrimaries(for profile: ColorInputProfile) -> Primaries {
        switch profile {
        case .canonLog3ToRec709, .canonLog2ToRec709:
            cinemaGamutPrimaries
        case .appleLogToRec709, .djiHLGToRec709:
            rec2020Primaries
        case .djiDLogMToRec709, .off:
            rec709Primaries
        }
    }

    /// Exact CPU reference of the mobile CST + basic grading pipeline (matching the Metal kernel).
    public static func evaluateGrade(
        rgbPrime: SIMD3<Double>,
        quantization: YCbCrQuantization,
        grade: MobileGradeConfiguration
    ) -> SIMD3<Double> {
        let bypassAll = grade.inputProfile == .off && grade.basic.isDefault && !grade.hasActiveLook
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

        case .appleLogToRec709:
            let raw = SIMD3(
                AppleLog.decode(rgbPrime.x),
                AppleLog.decode(rgbPrime.y),
                AppleLog.decode(rgbPrime.z)
            )
            let matrix = gamutMatrix(from: rec2020Primaries, to: rec709Primaries)
            linear = clampNonNegative(matrix * raw)

        case .djiDLogMToRec709:
            linear = clampNonNegative(SIMD3(
                DJIDLogM.decode(rgbPrime.x),
                DJIDLogM.decode(rgbPrime.y),
                DJIDLogM.decode(rgbPrime.z)
            ))

        case .djiHLGToRec709:
            let raw = SIMD3(
                HLGTransfer.inverseOETF(rgbPrime.x),
                HLGTransfer.inverseOETF(rgbPrime.y),
                HLGTransfer.inverseOETF(rgbPrime.z)
            )
            let matrix = gamutMatrix(from: rec2020Primaries, to: rec709Primaries)
            linear = clampNonNegative(matrix * raw)

        case .off:
            linear = SIMD3(
                Rec709Transfer.inverseOETF(rgbPrime.x),
                Rec709Transfer.inverseOETF(rgbPrime.y),
                Rec709Transfer.inverseOETF(rgbPrime.z)
            )
        }

        if let builtInLook = VideoBuiltInLook.from(presetID: grade.lookPresetID), grade.hasActiveLook {
            if grade.inputProfile.isLog && grade.toneMapping == .softRollOff {
                linear = SIMD3(
                    SoftHighlightRollOff.apply(linear.x),
                    SoftHighlightRollOff.apply(linear.y),
                    SoftHighlightRollOff.apply(linear.z)
                )
            }
            var encoded = grade.inputProfile.isLog
                ? SIMD3(Rec709Transfer.oetf(linear.x), Rec709Transfer.oetf(linear.y), Rec709Transfer.oetf(linear.z))
                : SIMD3(min(max(rgbPrime.x, 0.0), 1.0), min(max(rgbPrime.y, 0.0), 1.0), min(max(rgbPrime.z, 0.0), 1.0))

            let looked = applyBuiltInLook(encoded, look: builtInLook)
            encoded = simd_mix(encoded, looked, SIMD3<Double>(repeating: min(max(grade.lutIntensity, 0.0), 1.0)))

            if !grade.basic.isDefault {
                var postLinear = SIMD3(
                    Rec709Transfer.inverseOETF(encoded.x),
                    Rec709Transfer.inverseOETF(encoded.y),
                    Rec709Transfer.inverseOETF(encoded.z)
                )
                postLinear = applyBasicGrade(postLinear, basic: grade.basic)
                return SIMD3(
                    Rec709Transfer.oetf(postLinear.x),
                    Rec709Transfer.oetf(postLinear.y),
                    Rec709Transfer.oetf(postLinear.z)
                )
            }
            return encoded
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

    public static func applyBuiltInLook(_ input: SIMD3<Double>, look: VideoBuiltInLook) -> SIMD3<Double> {
        let lumaW = SIMD3<Double>(0.2126, 0.7152, 0.0722)
        var c = SIMD3(min(max(input.x, 0.0), 1.0), min(max(input.y, 0.0), 1.0), min(max(input.z, 0.0), 1.0))
        let luma = simd_dot(c, lumaW)
        let blackAnchor = smoothstep(edge0: 0.0, edge1: 0.08, x: luma)
        let shadowW = blackAnchor * (1.0 - smoothstep(edge0: 0.05, edge1: 0.44, x: luma))
        let highW = smoothstep(edge0: 0.44, edge1: 1.0, x: luma)

        func sCurve(_ v: SIMD3<Double>, strength: Double) -> SIMD3<Double> {
            let s = v * v * (SIMD3<Double>(repeating: 3.0) - 2.0 * v)
            return simd_mix(v, s, SIMD3<Double>(repeating: strength))
        }

        switch look {
        case .kodak2383:
            c = SIMD3(pow(c.x, 1.04), pow(c.y, 1.04), pow(c.z, 1.04))
            c = sCurve(c, strength: 0.36)
            let warmHi = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(1.05, 1.01, 0.92), SIMD3<Double>(repeating: highW))
            let coolSh = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(0.94, 0.98, 1.05), SIMD3<Double>(repeating: shadowW))
            c *= warmHi * coolSh
            let outLuma = simd_dot(c, lumaW)
            let sat = 1.08 - 0.16 * highW
            c = simd_mix(SIMD3<Double>(repeating: outLuma), c, SIMD3<Double>(repeating: sat))

        case .cinemaTealOrange:
            c = sCurve(c, strength: 0.30)
            let tealSh = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(0.86, 1.03, 1.12), SIMD3<Double>(repeating: shadowW))
            let orangeHi = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(1.10, 1.00, 0.86), SIMD3<Double>(repeating: highW))
            c *= tealSh * orangeHi
            let outLuma = simd_dot(c, lumaW)
            c = simd_mix(SIMD3<Double>(repeating: outLuma), c, SIMD3<Double>(repeating: 1.08))

        case .cleanDaily:
            c = sCurve(c, strength: 0.16)
            let liftedMid = SIMD3(pow(c.x, 0.92), pow(c.y, 0.92), pow(c.z, 0.92))
            c = simd_mix(c, liftedMid, SIMD3<Double>(repeating: blackAnchor * (1.0 - highW * 0.5)))
            let freshHi = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(0.99, 1.01, 1.03), SIMD3<Double>(repeating: highW))
            c *= freshHi
            let outLuma = simd_dot(c, lumaW)
            c = simd_mix(SIMD3<Double>(repeating: outLuma), c, SIMD3<Double>(repeating: 1.06))

        case .stageNight:
            c = SIMD3(pow(c.x, 1.06), pow(c.y, 1.06), pow(c.z, 1.06))
            func compressStage(_ x: Double) -> Double {
                guard x > 0.65 else { return x }
                return 0.65 + 0.35 * tanh((x - 0.65) / 0.35)
            }
            c = SIMD3(compressStage(c.x), compressStage(c.y), compressStage(c.z))
            let midLuma = simd_dot(c, lumaW)
            c = simd_mix(c, SIMD3<Double>(repeating: midLuma), SIMD3<Double>(repeating: highW * 0.35))
            let midW = blackAnchor * (1.0 - highW)
            let poise = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(1.02, 1.00, 0.96), SIMD3<Double>(repeating: midW * 0.5))
            c *= poise

        case .cinemaBW:
            let silverWeights = SIMD3<Double>(0.30, 0.56, 0.14)
            var mono = min(max(simd_dot(c, silverWeights), 0.0), 1.0)
            mono = pow(mono, 1.05)
            let monoCurve = mono * mono * (3.0 - 2.0 * mono)
            mono = mono + (monoCurve - mono) * 0.42
            let split = simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(0.98, 0.99, 1.03), SIMD3<Double>(repeating: shadowW * 0.35))
                * simd_mix(SIMD3<Double>(repeating: 1.0), SIMD3(1.02, 1.01, 0.98), SIMD3<Double>(repeating: highW * 0.35))
            c = SIMD3<Double>(repeating: mono) * split
        }

        return SIMD3(min(max(c.x, 0.0), 1.0), min(max(c.y, 0.0), 1.0), min(max(c.z, 0.0), 1.0))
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
