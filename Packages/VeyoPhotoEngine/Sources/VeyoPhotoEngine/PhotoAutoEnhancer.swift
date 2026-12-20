import CoreGraphics
import CoreImage
import Foundation
import VeyoMobileCore

// MARK: - V2 Smart Auto-Enhance Models

/// Coarse tonal/mood classification derived from an 8-bit sRGB histogram and color profile.
public enum PhotoKeyProfile: String, Codable, Equatable, Hashable, Sendable {
    case dramaticLight
    case lowKeyNight
    case flatUnderexposed
    case highKeyBright
    case overexposed
    case balanced

    public var displayTitle: String {
        switch self {
        case .dramaticLight: return "高反差光影"
        case .lowKeyNight: return "暗调 / 夜景"
        case .flatUnderexposed: return "偏暗 / 欠曝"
        case .highKeyBright: return "通透高调"
        case .overexposed: return "高光偏亮"
        case .balanced: return "影调均衡"
        }
    }
}

/// Objective tonal & chromatic fingerprint extracted from a <=160px 8-bit sRGB proxy.
public struct PhotoAnalysisProfile: Codable, Equatable, Hashable, Sendable {
    public let p05: Double
    public let p25: Double
    public let p50: Double
    public let p75: Double
    public let p95: Double
    public let spread: Double

    public let darkRatio: Double
    public let brightRatio: Double
    public let clipHigh: Double
    public let clipLow: Double

    public let meanSat: Double
    public let vividRatio: Double
    public let warmthIndex: Double
    public let highlightWarmth: Double
    public let shadowCoolness: Double
    public let aquaShadowRatio: Double

    /// Indexed by `HSLColorBand.allCases` (red, orange, yellow, green, aqua, blue, purple, magenta).
    public let bandWeights: [Double]
    public let bandPeakSat: [Double]

    public let hasPortrait: Bool
    public let portraitContext: PortraitContext
    public let hasSky: Bool

    public let detectedKey: PhotoKeyProfile
    public let diagnosisText: String
}

/// Expected tonal starting point and safety guards for a recommended style template.
public struct AutoStyleToneTarget: Codable, Equatable, Hashable, Sendable {
    public let targetP50: Double
    public let allowShadowLift: Bool
    public let allowBlackCrush: Bool
    public let highlightRecoveryBias: Double
}

public struct AutoStyleGuardRules: Codable, Equatable, Hashable, Sendable {
    public let maxSatBoostWhenVivid: Double
    public let protectSkinTone: Bool
    public let cleanOutlierHSL: Bool
}

public struct AutoStyleTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let reasonBadge: String
    public let targetTone: AutoStyleToneTarget
    public let guardRules: AutoStyleGuardRules
    public let baseRecipe: PhotoPresetRecipe
}

/// A single style card returned to the Auto-Enhance popup sheet.
public struct AutoStyleRecommendation: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { templateID }
    public let templateID: String
    public let name: String
    public let subtitle: String
    public let matchScore: Int
    public let reasonBadge: String
    public let synthesizedRecipe: PhotoPresetRecipe
}

/// User-selectable manual scene override for Smart Auto-Enhance recommendations.
public enum AutoEnhanceSceneOverride: String, CaseIterable, Identifiable, Codable, Equatable, Hashable, Sendable {
    case auto
    case portraitSingle
    case portraitGroup
    case general

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .auto: return "自动识别"
        case .portraitSingle: return "人像 · 单人"
        case .portraitGroup: return "人像 · 合照"
        case .general: return "通用 / 风景"
        }
    }
}

/// Complete session output for the "Analyze -> Recommend 3-4 Styles -> Adaptive Apply" flow.
public struct AutoEnhanceSessionResult: Codable, Equatable, Hashable, Sendable {
    public let analysis: PhotoAnalysisProfile
    public let recommendations: [AutoStyleRecommendation]
    public let defaultIntensity: Double
}

// MARK: - PhotoAutoEnhancer V2

/// Three-stage Smart Auto-Enhance engine:
/// 1. Diagnose original tonal key & color richness in 8-bit sRGB (<=160px, <2ms).
/// 2. Score 8 built-in style templates with smooth continuous ramps and select Top-4 (with Natural fallback).
/// 3. Synthesize `BaseCorrection + StyleTemplate * AdaptiveGuard` so every style adapts to the source exposure & chroma.
public struct PhotoAutoEnhancer: Sendable {
    public static let naturalStyleID = "auto.natural"
    public static let dramaticLightStyleID = "auto.dramatic_light"
    public static let portraitCleanGlowID = "portrait.clean_glow"
    public static let portraitSoftAiryID = "portrait.soft_airy"
    public static let portraitWarmFilmID = "portrait.warm_film"
    public static let portraitEventNaturalID = "portrait.event_natural"

    public init() {}

    /// Backward-compatible single-recipe entry point returning the #1 recommended style at 90% intensity.
    public func computeRecipe(from ciImage: CIImage, ciContext: CIContext) -> PhotoPresetRecipe {
        let session = analyzeAndRecommend(from: ciImage, ciContext: ciContext)
        guard let top = session.recommendations.first else {
            return .identity
        }
        return top.synthesizedRecipe.scaled(by: session.defaultIntensity)
    }

    /// Runs full image analysis, routes portrait vs. general templates, and returns Top-4 adaptive recommendations.
    public func analyzeAndRecommend(
        from ciImage: CIImage,
        ciContext: CIContext,
        hasPortrait: Bool = false,
        portraitContext: PortraitContext? = nil,
        hasSky: Bool = false,
        maxRecommendations: Int = 4
    ) -> AutoEnhanceSessionResult {
        let effectivePortrait: PortraitContext
        if let portraitContext, portraitContext.hasPortrait {
            effectivePortrait = portraitContext
        } else if hasPortrait {
            effectivePortrait = PortraitContext(
                hasPortrait: true,
                faceCount: 0,
                framing: .environmental,
                faceMeanLuma: nil,
                faceWarmth: nil
            )
        } else {
            effectivePortrait = .none
        }

        guard let analysis = analyze(
            ciImage: ciImage,
            ciContext: ciContext,
            portraitContext: effectivePortrait,
            hasSky: hasSky
        ) else {
            let fallback = AutoStyleRecommendation(
                templateID: Self.naturalStyleID,
                name: "自然还原",
                subtitle: "Natural",
                matchScore: 70,
                reasonBadge: "稳妥基准",
                synthesizedRecipe: .identity
            )
            let emptyAnalysis = PhotoAnalysisProfile(
                p05: 0.05, p25: 0.25, p50: 0.45, p75: 0.70, p95: 0.90, spread: 0.85,
                darkRatio: 0.20, brightRatio: 0.15, clipHigh: 0.0, clipLow: 0.0,
                meanSat: 0.25, vividRatio: 0.05, warmthIndex: 0.0, highlightWarmth: 0.0,
                shadowCoolness: 0.0, aquaShadowRatio: 0.0,
                bandWeights: Array(repeating: 0.0, count: 8),
                bandPeakSat: Array(repeating: 0.0, count: 8),
                hasPortrait: effectivePortrait.hasPortrait,
                portraitContext: effectivePortrait,
                hasSky: hasSky,
                detectedKey: .balanced, diagnosisText: "影调均衡"
            )
            return AutoEnhanceSessionResult(
                analysis: emptyAnalysis,
                recommendations: [fallback],
                defaultIntensity: 0.90
            )
        }

        let recommendations = buildRecommendations(for: analysis, maxRecommendations: maxRecommendations)
        return AutoEnhanceSessionResult(
            analysis: analysis,
            recommendations: recommendations,
            defaultIntensity: 0.90
        )
    }

    /// Recomputes Top-4 recommendations from a previously extracted `PhotoAnalysisProfile`
    /// under a manual scene override without re-running Apple Vision or pixel histogram analysis.
    public func recomputeRecommendations(
        from analysis: PhotoAnalysisProfile,
        override: AutoEnhanceSceneOverride,
        maxRecommendations: Int = 4
    ) -> AutoEnhanceSessionResult {
        let effectiveAnalysis: PhotoAnalysisProfile
        switch override {
        case .auto:
            effectiveAnalysis = analysis

        case .portraitSingle:
            let existing = analysis.portraitContext
            let singleFraming: PortraitFraming = (existing.framing == .closeUp || existing.framing == .halfBody)
                ? existing.framing
                : .halfBody
            let portrait = PortraitContext(
                hasPortrait: true,
                faceCount: 1,
                framing: singleFraming,
                faceMeanLuma: existing.faceMeanLuma,
                faceWarmth: existing.faceWarmth
            )
            effectiveAnalysis = PhotoAnalysisProfile(
                p05: analysis.p05, p25: analysis.p25, p50: analysis.p50, p75: analysis.p75, p95: analysis.p95,
                spread: analysis.spread,
                darkRatio: analysis.darkRatio, brightRatio: analysis.brightRatio,
                clipHigh: analysis.clipHigh, clipLow: analysis.clipLow,
                meanSat: analysis.meanSat, vividRatio: analysis.vividRatio,
                warmthIndex: analysis.warmthIndex, highlightWarmth: analysis.highlightWarmth,
                shadowCoolness: analysis.shadowCoolness, aquaShadowRatio: analysis.aquaShadowRatio,
                bandWeights: analysis.bandWeights, bandPeakSat: analysis.bandPeakSat,
                hasPortrait: true,
                portraitContext: portrait,
                hasSky: analysis.hasSky,
                detectedKey: analysis.detectedKey,
                diagnosisText: "已手动切换为：\(override.displayTitle)"
            )

        case .portraitGroup:
            let existing = analysis.portraitContext
            let portrait = PortraitContext(
                hasPortrait: true,
                faceCount: max(2, existing.faceCount),
                framing: .group,
                faceMeanLuma: existing.faceMeanLuma,
                faceWarmth: existing.faceWarmth
            )
            effectiveAnalysis = PhotoAnalysisProfile(
                p05: analysis.p05, p25: analysis.p25, p50: analysis.p50, p75: analysis.p75, p95: analysis.p95,
                spread: analysis.spread,
                darkRatio: analysis.darkRatio, brightRatio: analysis.brightRatio,
                clipHigh: analysis.clipHigh, clipLow: analysis.clipLow,
                meanSat: analysis.meanSat, vividRatio: analysis.vividRatio,
                warmthIndex: analysis.warmthIndex, highlightWarmth: analysis.highlightWarmth,
                shadowCoolness: analysis.shadowCoolness, aquaShadowRatio: analysis.aquaShadowRatio,
                bandWeights: analysis.bandWeights, bandPeakSat: analysis.bandPeakSat,
                hasPortrait: true,
                portraitContext: portrait,
                hasSky: analysis.hasSky,
                detectedKey: analysis.detectedKey,
                diagnosisText: "已手动切换为：\(override.displayTitle)"
            )

        case .general:
            effectiveAnalysis = PhotoAnalysisProfile(
                p05: analysis.p05, p25: analysis.p25, p50: analysis.p50, p75: analysis.p75, p95: analysis.p95,
                spread: analysis.spread,
                darkRatio: analysis.darkRatio, brightRatio: analysis.brightRatio,
                clipHigh: analysis.clipHigh, clipLow: analysis.clipLow,
                meanSat: analysis.meanSat, vividRatio: analysis.vividRatio,
                warmthIndex: analysis.warmthIndex, highlightWarmth: analysis.highlightWarmth,
                shadowCoolness: analysis.shadowCoolness, aquaShadowRatio: analysis.aquaShadowRatio,
                bandWeights: analysis.bandWeights, bandPeakSat: analysis.bandPeakSat,
                hasPortrait: false,
                portraitContext: .none,
                hasSky: analysis.hasSky,
                detectedKey: analysis.detectedKey,
                diagnosisText: "已手动切换为：\(override.displayTitle)"
            )
        }

        let recommendations = buildRecommendations(for: effectiveAnalysis, maxRecommendations: maxRecommendations)
        return AutoEnhanceSessionResult(
            analysis: effectiveAnalysis,
            recommendations: recommendations,
            defaultIntensity: 0.90
        )
    }

    private func buildRecommendations(
        for analysis: PhotoAnalysisProfile,
        maxRecommendations: Int
    ) -> [AutoStyleRecommendation] {
        let generalTemplates = Self.builtInTemplates()
        var scoredGeneral: [(template: AutoStyleTemplate, score: Double)] = generalTemplates.map { template in
            (template, score(template: template, for: analysis))
        }
        scoredGeneral.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            return lhs.template.id < rhs.template.id
        }

        let selected: [(template: AutoStyleTemplate, score: Double)]
        if analysis.portraitContext.hasPortrait {
            let portraitTemplates = Self.builtInPortraitTemplates()
            var scoredPortrait: [(template: AutoStyleTemplate, score: Double)] = portraitTemplates.map { template in
                (template, scorePortrait(template: template, for: analysis))
            }
            scoredPortrait.sort { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.001 {
                    return lhs.score > rhs.score
                }
                return lhs.template.id < rhs.template.id
            }

            let limit = max(1, min(maxRecommendations, scoredPortrait.count + scoredGeneral.count))
            var routed = Array(scoredPortrait.prefix(min(3, limit)))
            if limit >= 4 {
                if let naturalEntry = scoredGeneral.first(where: { $0.template.id == Self.naturalStyleID }),
                   let topGeneral = scoredGeneral.first {
                    // Use highest-scoring general template (or Natural fallback if scores are close / extreme exposure).
                    let useNatural = analysis.detectedKey == .flatUnderexposed
                        || analysis.detectedKey == .overexposed
                        || (topGeneral.score - naturalEntry.score) < 6.0
                    routed.append(useNatural ? naturalEntry : topGeneral)
                } else if let topGeneral = scoredGeneral.first {
                    routed.append(topGeneral)
                }
            }
            selected = routed
        } else {
            let limit = max(1, min(maxRecommendations, scoredGeneral.count))
            var routed = Array(scoredGeneral.prefix(limit))

            // Always keep "自然还原" as a safe fallback in slot 4 if the top 3 are all stylized looks.
            if limit >= 4,
               !routed.prefix(3).contains(where: { $0.template.id == Self.naturalStyleID }),
               let naturalEntry = scoredGeneral.first(where: { $0.template.id == Self.naturalStyleID }),
               !routed.contains(where: { $0.template.id == Self.naturalStyleID }) {
                routed[limit - 1] = naturalEntry
            }
            selected = routed
        }

        return selected.map { item in
            let recipe = synthesizeRecipe(analysis: analysis, template: item.template)
            return AutoStyleRecommendation(
                templateID: item.template.id,
                name: item.template.name,
                subtitle: item.template.subtitle,
                matchScore: Int(clamp(item.score.rounded(), 0.0, 100.0)),
                reasonBadge: dynamicReasonBadge(for: item.template, analysis: analysis),
                synthesizedRecipe: recipe
            )
        }
    }

    // MARK: - Stage 1: 8-bit sRGB Feature Extraction

    private func analyze(
        ciImage: CIImage,
        ciContext: CIContext,
        portraitContext: PortraitContext,
        hasSky: Bool
    ) -> PhotoAnalysisProfile? {
        let extent = ciImage.extent
        guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
            return nil
        }

        let originNormalized = (abs(extent.origin.x) > 0.001 || abs(extent.origin.y) > 0.001)
            ? ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            : ciImage
        let longEdge = max(originNormalized.extent.width, originNormalized.extent.height)
        let sampleImage: CIImage
        if longEdge > 160 {
            let scale = 160.0 / longEdge
            sampleImage = originNormalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            sampleImage = originNormalized
        }

        let width = max(1, Int(sampleImage.extent.width.rounded(.down)))
        let height = max(1, Int(sampleImage.extent.height.rounded(.down)))
        guard width >= 2, height >= 2 else { return nil }

        let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        ciContext.render(
            sampleImage,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: srgbColorSpace
        )

        let pixelCount = width * height
        var histogram = [Int](repeating: 0, count: 256)
        var darkCount = 0
        var brightCount = 0
        var clipHighCount = 0
        var clipLowCount = 0

        var satSum = 0.0
        var vividCount = 0
        var warmthSum = 0.0
        var highlightWarmthSum = 0.0
        var highlightCount = 0
        var shadowCoolSum = 0.0
        var shadowCount = 0
        var aquaShadowCount = 0

        var bandCounts = [Int](repeating: 0, count: 8)
        var bandPeakSat = [Double](repeating: 0.0, count: 8)

        for idx in 0..<pixelCount {
            let base = idx * 4
            let r = Double(pixels[base]) / 255.0
            let g = Double(pixels[base + 1]) / 255.0
            let b = Double(pixels[base + 2]) / 255.0

            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let bin = min(255, max(0, Int((luma * 255.0).rounded())))
            histogram[bin] += 1

            if luma < 0.22 { darkCount += 1 }
            if luma > 0.78 { brightCount += 1 }
            if luma > 0.94 { clipHighCount += 1 }
            if luma < 0.03 { clipLowCount += 1 }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 0.0001 ? (delta / maxC) : 0.0

            satSum += sat
            if sat > 0.65 { vividCount += 1 }

            let rbDiff = r - b
            warmthSum += rbDiff
            if luma > 0.70 {
                highlightWarmthSum += rbDiff
                highlightCount += 1
            }
            if luma < 0.30 {
                shadowCoolSum += (b - r)
                shadowCount += 1
            }

            if delta > 0.02 && sat > 0.12 {
                var hueDeg: Double
                if maxC == r {
                    hueDeg = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                } else if maxC == g {
                    hueDeg = 60.0 * (((b - r) / delta) + 2.0)
                } else {
                    hueDeg = 60.0 * (((r - g) / delta) + 4.0)
                }
                if hueDeg < 0 { hueDeg += 360.0 }

                let bandIdx = hueBandIndex(hueDegrees: hueDeg)
                bandCounts[bandIdx] += 1
                if sat > bandPeakSat[bandIdx] {
                    bandPeakSat[bandIdx] = sat
                }

                if luma < 0.30 && hueDeg >= 165.0 && hueDeg <= 210.0 && sat > 0.18 {
                    aquaShadowCount += 1
                }
            }
        }

        func quantile(_ q: Double) -> Double {
            let target = max(1, Int((Double(pixelCount) * q).rounded(.up)))
            var acc = 0
            for bin in 0..<256 {
                acc += histogram[bin]
                if acc >= target {
                    return Double(bin) / 255.0
                }
            }
            return 1.0
        }

        let p05 = quantile(0.05)
        let p25 = quantile(0.25)
        let p50 = quantile(0.50)
        let p75 = quantile(0.75)
        let p95 = quantile(0.95)
        let spread = max(0.05, p95 - p05)

        let total = Double(pixelCount)
        let darkRatio = Double(darkCount) / total
        let brightRatio = Double(brightCount) / total
        let clipHigh = Double(clipHighCount) / total
        let clipLow = Double(clipLowCount) / total
        let meanSat = satSum / total
        let vividRatio = Double(vividCount) / total
        let warmthIndex = warmthSum / total
        let highlightWarmth = highlightCount > 0 ? (highlightWarmthSum / Double(highlightCount)) : warmthIndex
        let shadowCoolness = shadowCount > 0 ? (shadowCoolSum / Double(shadowCount)) : -warmthIndex
        let aquaShadowRatio = shadowCount > 0 ? (Double(aquaShadowCount) / Double(shadowCount)) : 0.0
        let bandWeights = bandCounts.map { Double($0) / total }

        let detectedKey = classifyKey(
            p50: p50, p95: p95, spread: spread,
            darkRatio: darkRatio, brightRatio: brightRatio,
            clipHigh: clipHigh, clipLow: clipLow
        )
        let diagnosisText = buildDiagnosisText(
            key: detectedKey,
            p95: p95,
            meanSat: meanSat,
            clipHigh: clipHigh,
            warmthIndex: warmthIndex,
            portraitContext: portraitContext
        )

        return PhotoAnalysisProfile(
            p05: p05, p25: p25, p50: p50, p75: p75, p95: p95, spread: spread,
            darkRatio: darkRatio, brightRatio: brightRatio, clipHigh: clipHigh, clipLow: clipLow,
            meanSat: meanSat, vividRatio: vividRatio,
            warmthIndex: warmthIndex, highlightWarmth: highlightWarmth,
            shadowCoolness: shadowCoolness, aquaShadowRatio: aquaShadowRatio,
            bandWeights: bandWeights, bandPeakSat: bandPeakSat,
            hasPortrait: portraitContext.hasPortrait,
            portraitContext: portraitContext,
            hasSky: hasSky,
            detectedKey: detectedKey, diagnosisText: diagnosisText
        )
    }

    private func classifyKey(
        p50: Double,
        p95: Double,
        spread: Double,
        darkRatio: Double,
        brightRatio: Double,
        clipHigh: Double,
        clipLow: Double
    ) -> PhotoKeyProfile {
        if darkRatio > 0.42 && p95 > 0.80 && spread > 0.70 {
            return .dramaticLight
        }
        if p50 < 0.28 && brightRatio < 0.10 && clipLow > 0.02 {
            return .lowKeyNight
        }
        if p50 < 0.36 && p95 < 0.74 {
            return .flatUnderexposed
        }
        if p50 > 0.62 && clipHigh >= 0.05 {
            return .overexposed
        }
        if p50 > 0.58 && clipHigh < 0.05 {
            return .highKeyBright
        }
        return .balanced
    }

    private func buildDiagnosisText(
        key: PhotoKeyProfile,
        p95: Double,
        meanSat: Double,
        clipHigh: Double,
        warmthIndex: Double,
        portraitContext: PortraitContext
    ) -> String {
        if portraitContext.hasPortrait {
            let faceLuma = portraitContext.faceMeanLuma
            let faceWarmth = portraitContext.faceWarmth ?? 0.0
            let isBacklit = (faceLuma.map { $0 < 0.42 } ?? false)
                && (p95 > 0.80 || clipHigh > 0.02 || key == .dramaticLight)

            if portraitContext.framing == .group {
                return isBacklit
                    ? "检测到逆光多人合照，已优先均衡面部与高光"
                    : "检测到多人合照，推荐自然稳肤色方案"
            }
            if isBacklit {
                return "检测到逆光人像，已优先提亮面部与头发细节"
            }
            if let faceLuma, faceLuma < 0.42 {
                return "检测到暗环境人像，已适度提亮面部与暗部细节"
            }
            if (faceLuma.map { $0 > 0.72 } ?? false) || key == .overexposed {
                return "检测到高光偏亮人像，已优先稳住面部高光细节"
            }
            if faceWarmth > 0.14 {
                return "检测到单人肖像，已优化肤色通透度并去黄提亮"
            }
            if portraitContext.framing == .environmental {
                return "检测到环境人像，已均衡人物与背景光影层次"
            }
            return "检测到单人肖像，已优化肤色通透度"
        }

        var parts: [String] = []
        switch key {
        case .dramaticLight:
            parts.append("光影反差鲜明")
        case .lowKeyNight:
            parts.append("暗调氛围浓厚")
        case .flatUnderexposed:
            parts.append("整体偏暗欠曝")
        case .overexposed:
            parts.append("整体偏亮且高光易溢出")
        case .highKeyBright:
            parts.append("画面轻盈高调")
        case .balanced:
            parts.append("基础影调均衡")
        }

        if clipHigh > 0.03 && key != .overexposed {
            parts.append("局部高光偏亮")
        }
        if meanSat < 0.22 {
            parts.append("色彩偏淡")
        } else if meanSat > 0.38 {
            parts.append("色彩浓郁")
        }
        if warmthIndex > 0.10 {
            parts.append("环境偏暖")
        } else if warmthIndex < -0.10 {
            parts.append("环境偏冷")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Stage 2: Smooth Style Scoring

    private func score(template: AutoStyleTemplate, for a: PhotoAnalysisProfile) -> Double {
        let redW = a.bandWeights[0]
        let orangeW = a.bandWeights[1]
        let yellowW = a.bandWeights[2]
        let greenW = a.bandWeights[3]
        let aquaW = a.bandWeights[4]
        let blueW = a.bandWeights[5]
        let orangePeak = a.bandPeakSat[1]

        let rawScore: Double
        switch template.id {
        case Self.dramaticLightStyleID:
            rawScore = 50.0
                + 26.0 * ramp(a.darkRatio, 0.35, 0.60) * ramp(a.p95, 0.76, 0.92)
                + 14.0 * ramp(a.spread, 0.65, 0.88)
                + 8.0 * ramp(0.28 - a.meanSat, 0.0, 0.16)
                - 18.0 * ramp(a.p50, 0.58, 0.72)

        case "builtin.pro400h":
            let skyTerm = a.hasSky ? 1.0 : ramp(blueW + aquaW, 0.15, 0.40)
            rawScore = 48.0
                + 22.0 * ramp(a.p50, 0.46, 0.66)
                + 14.0 * ramp(0.75 - a.spread, 0.0, 0.30)
                + 10.0 * ramp(0.32 - a.meanSat, 0.0, 0.18)
                + 8.0 * skyTerm
                - 25.0 * ramp(a.darkRatio, 0.45, 0.68)

        case "builtin.classic_neg":
            rawScore = 50.0
                + 16.0 * ramp(a.spread, 0.55, 0.85)
                + 14.0 * ramp(a.meanSat, 0.22, 0.45)
                + 12.0 * ramp(greenW + redW + blueW, 0.25, 0.55)
                + 8.0 * ramp(a.darkRatio, 0.25, 0.50)
                - 12.0 * (a.hasPortrait ? 1.0 : 0.0)

        case "builtin.portra400":
            rawScore = 48.0
                + 30.0 * (a.hasPortrait ? 1.0 : 0.0)
                + 16.0 * ramp(orangeW, 0.12, 0.35) * ramp(0.55 - orangePeak, -0.20, 0.20)
                + 10.0 * ramp(a.p50, 0.38, 0.58)
                + 8.0 * ramp(0.80 - a.spread, 0.0, 0.25)

        case "builtin.nostalgic_neg":
            rawScore = 46.0
                + 22.0 * ramp(a.warmthIndex, 0.02, 0.16)
                + 16.0 * ramp(a.highlightWarmth, 0.04, 0.18)
                + 12.0 * ramp(orangeW + yellowW, 0.18, 0.45)
                - 16.0 * ramp(-a.warmthIndex, 0.04, 0.16)

        case "builtin.dreamy_mist":
            rawScore = 46.0
                + 20.0 * ramp(a.clipHigh, 0.015, 0.08) * ramp(a.darkRatio, 0.30, 0.60)
                + 14.0 * ramp(a.p95, 0.85, 0.98)
                + 10.0 * (a.hasPortrait ? 1.0 : 0.0)
                - 14.0 * ramp(0.65 - a.p95, 0.0, 0.20)

        case "builtin.classic_bw":
            rawScore = 44.0
                + 22.0 * ramp(a.spread, 0.68, 0.90)
                + 16.0 * ramp(0.20 - a.meanSat, 0.0, 0.12)
                + 12.0 * ramp(a.darkRatio, 0.40, 0.65)
                - 14.0 * ramp(a.meanSat, 0.35, 0.55)

        default: // auto.natural
            rawScore = 62.0
                + 12.0 * ramp(0.36 - a.p50, 0.0, 0.16)
                + 12.0 * ramp(a.p50 - 0.62, 0.0, 0.16)
        }

        return clamp(rawScore, 0.0, 100.0)
    }

    private func scorePortrait(template: AutoStyleTemplate, for a: PhotoAnalysisProfile) -> Double {
        let p = a.portraitContext
        let faceLuma = p.faceMeanLuma ?? a.p50
        let faceWarmth = p.faceWarmth ?? a.warmthIndex
        let isBacklit = faceLuma < 0.42 && (a.p95 > 0.80 || a.clipHigh > 0.02 || a.detectedKey == .dramaticLight)
        let isGroup = p.framing == .group

        let rawScore: Double
        switch template.id {
        case Self.portraitCleanGlowID:
            let singleBonus = (p.framing == .closeUp || p.framing == .halfBody) ? 10.0 : 0.0
            rawScore = 62.0
                + singleBonus
                + 16.0 * ramp(faceWarmth, 0.04, 0.20)
                + 10.0 * ramp(0.70 - a.spread, 0.0, 0.28)
                + 6.0 * ramp(0.58 - faceLuma, -0.08, 0.18)
                - 12.0 * (isGroup ? 1.0 : 0.0)

        case Self.portraitSoftAiryID:
            rawScore = 58.0
                + (isBacklit ? 22.0 : 0.0)
                + 14.0 * ramp(a.clipHigh, 0.015, 0.07)
                + 10.0 * ramp(a.spread, 0.65, 0.90)
                + 8.0 * (a.hasSky ? 1.0 : ramp(a.bandWeights[3] + a.bandWeights[5], 0.15, 0.45))
                - 8.0 * (isGroup ? 1.0 : 0.0)

        case Self.portraitWarmFilmID:
            rawScore = 56.0
                + 18.0 * ramp(a.warmthIndex, 0.02, 0.16)
                + 12.0 * ramp(a.highlightWarmth, 0.03, 0.16)
                + 10.0 * ramp(a.darkRatio, 0.25, 0.55)
                + 6.0 * (p.framing == .environmental ? 1.0 : 0.0)
                - 12.0 * ramp(-a.warmthIndex, 0.04, 0.16)
                - 10.0 * (isGroup ? 1.0 : 0.0)

        case Self.portraitEventNaturalID:
            rawScore = 58.0
                + (isGroup ? 28.0 : 0.0)
                + 14.0 * ramp(a.spread, 0.65, 0.90)
                + 10.0 * ramp(a.vividRatio, 0.05, 0.20)
                + 8.0 * ramp(a.clipHigh, 0.02, 0.08)
                + 6.0 * (a.detectedKey == .dramaticLight || a.detectedKey == .overexposed ? 1.0 : 0.0)

        default:
            rawScore = 50.0
        }

        return clamp(rawScore, 0.0, 100.0)
    }

    private func dynamicReasonBadge(for template: AutoStyleTemplate, analysis: PhotoAnalysisProfile) -> String {
        let p = analysis.portraitContext
        let faceLuma = p.faceMeanLuma ?? analysis.p50
        let faceWarmth = p.faceWarmth ?? analysis.warmthIndex
        let isBacklit = faceLuma < 0.42 && (analysis.p95 > 0.80 || analysis.clipHigh > 0.02 || analysis.detectedKey == .dramaticLight)

        switch template.id {
        case Self.portraitCleanGlowID:
            return faceWarmth > 0.10 ? "透亮去黄" : "清透通亮"
        case Self.portraitSoftAiryID:
            return isBacklit ? "逆光柔化" : "空气柔肤"
        case Self.portraitWarmFilmID:
            return analysis.warmthIndex > 0.06 ? "暖光氛围" : "胶片血气"
        case Self.portraitEventNaturalID:
            return p.framing == .group ? "合照稳肤色" : "纪实耐看"
        default:
            break
        }

        if template.id == Self.dramaticLightStyleID && analysis.detectedKey == .dramaticLight {
            return "强光影首推"
        }
        if template.id == "builtin.portra400" && analysis.hasPortrait {
            return "人像肤色适配"
        }
        if template.id == Self.naturalStyleID && (analysis.detectedKey == .flatUnderexposed || analysis.detectedKey == .overexposed) {
            return "精准纠偏"
        }
        return template.reasonBadge
    }

    // MARK: - Stage 3: BaseCorrection + StyleTemplate * AdaptiveGuard

    public func synthesizeRecipe(
        analysis a: PhotoAnalysisProfile,
        template: AutoStyleTemplate
    ) -> PhotoPresetRecipe {
        let tone = template.targetTone
        let guardRules = template.guardRules
        let style = template.baseRecipe

        // 1. Exposure normalization towards the template's expected tonal key.
        var baseEV = clamp((tone.targetP50 - a.p50) * 1.45, -0.75, 0.85)
        if a.p95 > 0.86 || a.clipHigh > 0.03 {
            baseEV = min(baseEV, 0.10)
        }
        if a.p95 > 0.93 || a.clipHigh > 0.06 {
            baseEV = min(baseEV, 0.0)
        }
        baseEV = (baseEV * 20.0).rounded() / 20.0

        // 2. Highlight recovery paired with proportional Whites lift for clarity.
        var baseHighlights = 0.0
        if a.p95 > 0.78 || a.clipHigh > 0.015 {
            let rawHL = max(0.0, a.p95 - 0.78) * 200.0 + max(0.0, a.clipHigh - 0.015) * 280.0
            baseHighlights = -clamp(rawHL * tone.highlightRecoveryBias, 10.0, 65.0)
        }

        var baseWhites = 0.0
        if baseHighlights < -20.0 {
            baseWhites = clamp((-baseHighlights - 20.0) * 0.30, 0.0, 15.0)
        } else if a.p95 < 0.74 {
            baseWhites = clamp((0.80 - a.p95) * 65.0, 0.0, 22.0)
        }

        // 3. Separate Shadow recovery (underexposed) vs. Black crush (hazy darks).
        var baseShadows = 0.0
        if tone.allowShadowLift && a.p05 < 0.06 && a.p50 < 0.36 && a.p95 < 0.76 {
            baseShadows = clamp((0.36 - a.p50) * 90.0 + (0.06 - a.p05) * 150.0, 8.0, 32.0)
        }

        var baseBlacks = 0.0
        if tone.allowBlackCrush && a.p05 > 0.05 {
            baseBlacks = -clamp((a.p05 - 0.03) * 240.0, 8.0, 36.0)
        }

        // 3b. Face-Aware Base Correction when Apple Vision detected faces.
        if a.portraitContext.hasPortrait, let faceLuma = a.portraitContext.faceMeanLuma {
            if faceLuma < 0.42 {
                let darkDeficit = ramp(0.42 - faceLuma, 0.0, 0.24)
                let maxLiftEV = a.clipHigh > 0.05 ? 0.35 : 0.45
                baseEV = max(baseEV, min(maxLiftEV, 0.15 + 0.30 * darkDeficit))
                if tone.allowShadowLift {
                    baseShadows = max(baseShadows, clamp(8.0 + 14.0 * darkDeficit, 8.0, 22.0))
                }
                if a.p95 > 0.78 || a.clipHigh > 0.015 {
                    baseHighlights = min(baseHighlights, -clamp(12.0 + 22.0 * darkDeficit, 12.0, 36.0))
                    baseWhites = min(baseWhites, -clamp(4.0 + 8.0 * darkDeficit, 4.0, 12.0))
                }
            } else if faceLuma > 0.72 {
                let brightExcess = ramp(faceLuma - 0.72, 0.0, 0.20)
                baseEV = min(baseEV, -(0.10 + 0.30 * brightExcess))
                baseHighlights = min(baseHighlights, -clamp(12.0 + 24.0 * brightExcess, 12.0, 38.0))
                baseWhites = min(baseWhites, -clamp(4.0 + 8.0 * brightExcess, 4.0, 12.0))
            }
            baseEV = (baseEV * 20.0).rounded() / 20.0
        }

        // 4. Adaptive chroma guard: dull originals get global lift; vivid originals attenuate boosts.
        let satGuard = 1.0 - (1.0 - guardRules.maxSatBoostWhenVivid) * ramp(a.meanSat, 0.24, 0.42)
        var adjVib = style.vibrance > 0 ? style.vibrance * satGuard : style.vibrance
        let adjSat = style.saturation > 0 ? style.saturation * satGuard : style.saturation

        if !style.isMonochrome && a.meanSat < 0.22 {
            adjVib += clamp((0.22 - a.meanSat) * 80.0, 4.0, 10.0)
        }

        // 5. Prevent compounding white-balance cast (and avoid yellowing warm skin tones).
        var adjTemp = style.temperature
        if adjTemp > 0 && a.warmthIndex > 0.08 {
            adjTemp *= (1.0 - 0.55 * ramp(a.warmthIndex, 0.08, 0.20))
        } else if adjTemp < 0 && a.warmthIndex < -0.08 {
            adjTemp *= (1.0 - 0.55 * ramp(-a.warmthIndex, 0.08, 0.20))
        }
        if a.portraitContext.hasPortrait, adjTemp > 0, let faceWarmth = a.portraitContext.faceWarmth, faceWarmth > 0.14 {
            adjTemp *= (1.0 - 0.60 * ramp(faceWarmth, 0.14, 0.28))
        }

        // 6. Local HSL outlier cleanup (reign in distracting high-chroma patches & cyan shadow cast).
        var finalMixer = style.colorMixer
        if guardRules.cleanOutlierHSL && !style.isMonochrome {
            let allBands = HSLColorBand.allCases
            for (idx, band) in allBands.enumerated() where idx < a.bandPeakSat.count && idx < a.bandWeights.count {
                if a.bandPeakSat[idx] > 0.72 && a.bandWeights[idx] < 0.25 {
                    let skinFactor = (guardRules.protectSkinTone && band == .orange) ? 0.4 : 1.0
                    let deltaSat = clamp((a.bandPeakSat[idx] - 0.72) * 55.0 * skinFactor, 4.0, 16.0)
                    var current = finalMixer[band]
                    current.saturation = clamp(current.saturation - deltaSat, -100.0, 100.0)
                    finalMixer[band] = current
                }
            }

            if a.aquaShadowRatio > 0.12 && template.id == Self.dramaticLightStyleID {
                var aqua = finalMixer[.aqua]
                aqua.hue = clamp(aqua.hue + 12.0, -100.0, 100.0)
                finalMixer[.aqua] = aqua

                var blue = finalMixer[.blue]
                blue.saturation = clamp(blue.saturation - 10.0, -100.0, 100.0)
                blue.luminance = clamp(blue.luminance - 8.0, -100.0, 100.0)
                finalMixer[.blue] = blue
            }
        }

        let isPortrait = a.portraitContext.hasPortrait
        let flatContrastBoost = isPortrait ? (a.spread < 0.50 ? 2.0 : 0.0) : (a.spread < 0.58 ? 6.0 : 0.0)

        let rawExposure = baseEV + style.exposure
        let rawContrast = style.contrast + flatContrastBoost
        let rawShadows = baseShadows + style.shadows
        let rawTexture = isPortrait ? min(style.texture, 0.0) : style.texture
        let rawClarity = isPortrait ? min(style.clarity, 0.0) : style.clarity

        return PhotoPresetRecipe(
            exposure: isPortrait ? clamp(rawExposure, -0.90, 0.85) : clamp(rawExposure, -1.20, 1.20),
            contrast: (isPortrait ? clamp(rawContrast, -18.0, 16.0) : clamp(rawContrast, -30.0, 40.0)).rounded(),
            highlights: clamp(baseHighlights + style.highlights, -85.0, 40.0).rounded(),
            shadows: (isPortrait ? clamp(rawShadows, -15.0, 34.0) : clamp(rawShadows, -35.0, 50.0)).rounded(),
            whites: clamp(baseWhites + style.whites, -35.0, 35.0).rounded(),
            blacks: clamp(baseBlacks + style.blacks, -60.0, 35.0).rounded(),
            temperature: clamp(adjTemp, -25.0, 25.0).rounded(),
            tint: clamp(style.tint, -20.0, 20.0).rounded(),
            texture: rawTexture,
            clarity: rawClarity,
            dehaze: style.dehaze,
            vibrance: (isPortrait ? clamp(adjVib, -15.0, 18.0) : clamp(adjVib, -25.0, 30.0)).rounded(),
            saturation: (isPortrait ? clamp(adjSat, -20.0, 10.0) : clamp(adjSat, -35.0, 25.0)).rounded(),
            toneCurve: style.toneCurve,
            colorMixer: finalMixer,
            pointColor: style.pointColor,
            bloom: style.bloom,
            grain: style.grain,
            isMonochrome: style.isMonochrome
        )
    }

    // MARK: - Built-in 8 Style Templates

    public static func builtInTemplates() -> [AutoStyleTemplate] {
        let presetByID = Dictionary(uniqueKeysWithValues: PhotoPreset.builtInPresets.map { ($0.id, $0) })

        let naturalTemplate = AutoStyleTemplate(
            id: naturalStyleID,
            name: "自然还原",
            subtitle: "Natural",
            reasonBadge: "通透基准",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.45,
                allowShadowLift: true,
                allowBlackCrush: true,
                highlightRecoveryBias: 1.0
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.35,
                protectSkinTone: true,
                cleanOutlierHSL: false
            ),
            baseRecipe: PhotoPresetRecipe(
                contrast: 8,
                vibrance: 8
            )
        )

        let dramaticLightTemplate = AutoStyleTemplate(
            id: dramaticLightStyleID,
            name: "光影对比",
            subtitle: "Light & Shadow",
            reasonBadge: "明暗冷暖",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.36,
                allowShadowLift: false,
                allowBlackCrush: true,
                highlightRecoveryBias: 1.1
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.30,
                protectSkinTone: false,
                cleanOutlierHSL: true
            ),
            baseRecipe: PhotoPresetRecipe(
                contrast: 10,
                whites: 10,
                blacks: -20,
                vibrance: 12,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.012),
                        ToneCurvePoint(x: 0.25, y: 0.215),
                        ToneCurvePoint(x: 0.50, y: 0.50),
                        ToneCurvePoint(x: 0.75, y: 0.775),
                        ToneCurvePoint(x: 1.0, y: 0.988)
                    ],
                    red: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.50, y: 0.505),
                        ToneCurvePoint(x: 0.75, y: 0.77),
                        ToneCurvePoint(x: 1.0, y: 1.0)
                    ],
                    blue: [
                        ToneCurvePoint(x: 0.0, y: 0.012),
                        ToneCurvePoint(x: 0.25, y: 0.27),
                        ToneCurvePoint(x: 0.75, y: 0.735),
                        ToneCurvePoint(x: 1.0, y: 0.98)
                    ],
                    refineSaturation: 15
                )
            )
        )

        var list: [AutoStyleTemplate] = [naturalTemplate, dramaticLightTemplate]

        if let pro400h = presetByID["builtin.pro400h"] {
            list.append(AutoStyleTemplate(
                id: pro400h.id,
                name: pro400h.name,
                subtitle: pro400h.subtitle,
                reasonBadge: "轻盈通透",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.55,
                    allowShadowLift: true,
                    allowBlackCrush: false,
                    highlightRecoveryBias: 0.85
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.40,
                    protectSkinTone: true,
                    cleanOutlierHSL: false
                ),
                baseRecipe: pro400h.recipe
            ))
        }

        if let classicNeg = presetByID["builtin.classic_neg"] {
            list.append(AutoStyleTemplate(
                id: classicNeg.id,
                name: classicNeg.name,
                subtitle: classicNeg.subtitle,
                reasonBadge: "街头胶片",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.42,
                    allowShadowLift: false,
                    allowBlackCrush: true,
                    highlightRecoveryBias: 1.0
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.30,
                    protectSkinTone: false,
                    cleanOutlierHSL: true
                ),
                baseRecipe: classicNeg.recipe
            ))
        }

        if let portra = presetByID["builtin.portra400"] {
            list.append(AutoStyleTemplate(
                id: portra.id,
                name: portra.name,
                subtitle: portra.subtitle,
                reasonBadge: "柔和肤色",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.48,
                    allowShadowLift: true,
                    allowBlackCrush: false,
                    highlightRecoveryBias: 0.90
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.35,
                    protectSkinTone: true,
                    cleanOutlierHSL: true
                ),
                baseRecipe: portra.recipe
            ))
        }

        if let nostalgic = presetByID["builtin.nostalgic_neg"] {
            list.append(AutoStyleTemplate(
                id: nostalgic.id,
                name: nostalgic.name,
                subtitle: nostalgic.subtitle,
                reasonBadge: "暖调氛围",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.43,
                    allowShadowLift: true,
                    allowBlackCrush: true,
                    highlightRecoveryBias: 1.0
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.30,
                    protectSkinTone: true,
                    cleanOutlierHSL: true
                ),
                baseRecipe: nostalgic.recipe
            ))
        }

        if let dreamy = presetByID["builtin.dreamy_mist"] {
            list.append(AutoStyleTemplate(
                id: dreamy.id,
                name: dreamy.name,
                subtitle: dreamy.subtitle,
                reasonBadge: "柔光光晕",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.44,
                    allowShadowLift: true,
                    allowBlackCrush: false,
                    highlightRecoveryBias: 0.75
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.40,
                    protectSkinTone: true,
                    cleanOutlierHSL: false
                ),
                baseRecipe: dreamy.recipe
            ))
        }

        if let bw = presetByID["builtin.classic_bw"] {
            list.append(AutoStyleTemplate(
                id: bw.id,
                name: bw.name,
                subtitle: bw.subtitle,
                reasonBadge: "纯粹光影",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.40,
                    allowShadowLift: false,
                    allowBlackCrush: true,
                    highlightRecoveryBias: 1.05
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.0,
                    protectSkinTone: false,
                    cleanOutlierHSL: false
                ),
                baseRecipe: bw.recipe
            ))
        }

        return list
    }

    // MARK: - Built-in 4 Portrait Style Templates

    public static func builtInPortraitTemplates() -> [AutoStyleTemplate] {
        let cleanGlow = AutoStyleTemplate(
            id: portraitCleanGlowID,
            name: "清透冷白",
            subtitle: "Clean Glow",
            reasonBadge: "透亮去黄",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.52,
                allowShadowLift: true,
                allowBlackCrush: false,
                highlightRecoveryBias: 0.85
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.30,
                protectSkinTone: true,
                cleanOutlierHSL: true
            ),
            baseRecipe: PhotoPresetRecipe(
                exposure: 0.12,
                highlights: 6,
                shadows: 10,
                whites: -8,
                blacks: 10,
                texture: -8,
                clarity: -6,
                vibrance: 6,
                saturation: 3,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.03),
                        ToneCurvePoint(x: 0.25, y: 0.25),
                        ToneCurvePoint(x: 0.50, y: 0.54),
                        ToneCurvePoint(x: 0.78, y: 0.80),
                        ToneCurvePoint(x: 1.0, y: 0.96)
                    ],
                    refineSaturation: 8
                ),
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: -6, saturation: -10, luminance: 12)
                )
            )
        )

        let softAiry = AutoStyleTemplate(
            id: portraitSoftAiryID,
            name: "日系柔光",
            subtitle: "Soft Airy",
            reasonBadge: "逆光柔化",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.55,
                allowShadowLift: true,
                allowBlackCrush: false,
                highlightRecoveryBias: 0.90
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.25,
                protectSkinTone: true,
                cleanOutlierHSL: false
            ),
            baseRecipe: PhotoPresetRecipe(
                exposure: 0.22,
                contrast: -8,
                highlights: -12,
                shadows: 18,
                blacks: 12,
                texture: -10,
                clarity: -10,
                dehaze: -6,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.03),
                        ToneCurvePoint(x: 0.25, y: 0.27),
                        ToneCurvePoint(x: 0.50, y: 0.53),
                        ToneCurvePoint(x: 0.78, y: 0.79),
                        ToneCurvePoint(x: 1.0, y: 0.97)
                    ],
                    refineSaturation: 6
                ),
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: -2, saturation: -8, luminance: 10),
                    green: HSLBandAdjustment(hue: 0, saturation: -12, luminance: 6),
                    blue: HSLBandAdjustment(hue: 0, saturation: -12, luminance: 6)
                ),
                bloom: 12
            )
        )

        let warmFilm = AutoStyleTemplate(
            id: portraitWarmFilmID,
            name: "暖调胶片",
            subtitle: "Warm Film",
            reasonBadge: "胶片血气",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.48,
                allowShadowLift: true,
                allowBlackCrush: false,
                highlightRecoveryBias: 0.85
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.30,
                protectSkinTone: true,
                cleanOutlierHSL: true
            ),
            baseRecipe: PhotoPresetRecipe(
                blacks: 6,
                temperature: 6,
                texture: -6,
                clarity: -5,
                vibrance: 10,
                saturation: 4,
                toneCurve: ToneCurveSettings(
                    rgb: [
                        ToneCurvePoint(x: 0.0, y: 0.04),
                        ToneCurvePoint(x: 0.25, y: 0.235),
                        ToneCurvePoint(x: 0.50, y: 0.505),
                        ToneCurvePoint(x: 0.76, y: 0.78),
                        ToneCurvePoint(x: 1.0, y: 0.95)
                    ],
                    red: [
                        ToneCurvePoint(x: 0.0, y: 0.0),
                        ToneCurvePoint(x: 0.25, y: 0.245),
                        ToneCurvePoint(x: 0.50, y: 0.50),
                        ToneCurvePoint(x: 0.78, y: 0.795),
                        ToneCurvePoint(x: 1.0, y: 1.0)
                    ],
                    blue: [
                        ToneCurvePoint(x: 0.0, y: 0.015),
                        ToneCurvePoint(x: 0.25, y: 0.262),
                        ToneCurvePoint(x: 0.50, y: 0.50),
                        ToneCurvePoint(x: 0.78, y: 0.768),
                        ToneCurvePoint(x: 1.0, y: 0.975)
                    ],
                    refineSaturation: 12
                ),
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: -3, saturation: -4, luminance: 8)
                ),
                grain: 20
            )
        )

        let eventNatural = AutoStyleTemplate(
            id: portraitEventNaturalID,
            name: "纪实自然",
            subtitle: "Event Natural",
            reasonBadge: "合照稳肤色",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.49,
                allowShadowLift: true,
                allowBlackCrush: false,
                highlightRecoveryBias: 1.0
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.25,
                protectSkinTone: true,
                cleanOutlierHSL: true
            ),
            baseRecipe: PhotoPresetRecipe(
                contrast: -6,
                highlights: -14,
                shadows: 14,
                whites: -10,
                blacks: 14,
                texture: -4,
                clarity: -3,
                colorMixer: PhotoColorMixerSettings(
                    orange: HSLBandAdjustment(hue: -2, saturation: -5, luminance: 6)
                ),
                bloom: 0,
                grain: 0
            )
        )

        return [cleanGlow, softAiry, warmFilm, eventNatural]
    }

    // MARK: - Math Helpers

    private func hueBandIndex(hueDegrees h: Double) -> Int {
        // 0: red, 1: orange, 2: yellow, 3: green, 4: aqua, 5: blue, 6: purple, 7: magenta
        switch h {
        case 0..<18, 342...360: return 0
        case 18..<45: return 1
        case 45..<75: return 2
        case 75..<155: return 3
        case 155..<200: return 4
        case 200..<255: return 5
        case 255..<295: return 6
        default: return 7
        }
    }

    private func ramp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        guard abs(hi - lo) > 1e-6 else { return x >= hi ? 1.0 : 0.0 }
        return clamp((x - lo) / (hi - lo), 0.0, 1.0)
    }

    private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(x, lo), hi)
    }
}
