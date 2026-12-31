import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Pre-culling scene workflow mode: Portrait-only, Landscape-only, or All (hybrid auto-routing).
public enum PhotoFilterSceneMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case portrait
    case landscape
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .portrait: "人像筛选"
        case .landscape: "风景筛选"
        case .all: "全部筛选"
        }
    }

    public var shortTitle: String {
        switch self {
        case .portrait: "人像"
        case .landscape: "风景"
        case .all: "全部"
        }
    }

    public var subtitle: String {
        switch self {
        case .portrait: "优先识别人脸与眼部合焦，支持路人忽略、闭眼检测与人物注册"
        case .landscape: "多区域锐度评估（避开天空干扰）+ 手抖模糊与曝光高光检测"
        case .all: "智能识别场景：有人像按人脸合焦判分，无主体人脸按风景锐度判分"
        }
    }

    public var iconName: String {
        switch self {
        case .portrait: "person.crop.rectangle"
        case .landscape: "mountain.2"
        case .all: "square.grid.2x2"
        }
    }
}

/// Three-tier adjustable strictness for smart photo culling.
public enum PhotoFilterIntensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case high
    case medium
    case low

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .high: "高 · 严格"
        case .medium: "中 · 均衡"
        case .low: "低 · 宽松"
        }
    }

    public var shortTitle: String {
        switch self {
        case .high: "高强度"
        case .medium: "中强度"
        case .low: "低强度"
        }
    }

    public func ruleDescription(for mode: PhotoFilterSceneMode) -> String {
        switch mode {
        case .portrait:
            switch self {
            case .high: "画面中所有主体人脸都必须清晰合焦才通过"
            case .medium: "只要有任意 1 张主体人脸清晰合焦即可通过"
            case .low: "只要人物未严重跑焦或剧烈糊片即可勉强通过"
            }
        case .landscape:
            switch self {
            case .high: "风景主体多区域清晰锐利且曝光无严重过曝/死黑"
            case .medium: "主体区域清晰稳定，允许轻微大光比反差"
            case .low: "只要画面未明显手抖模糊即可通过"
            }
        case .all:
            switch self {
            case .high: "人像要求全员合焦；风景要求锐利且曝光健康"
            case .medium: "人像任一主体合焦即过；风景主体清晰即过"
            case .low: "综合宽松保底，仅淘汰明显跑焦或严重糊片"
            }
        }
    }

    public var facePassThreshold: Double {
        switch self {
        case .high: 62.0
        case .medium: 56.0
        case .low: 34.0
        }
    }

    public var landscapePassThreshold: Double {
        switch self {
        case .high: 60.0
        case .medium: 48.0
        case .low: 32.0
        }
    }
}

public struct PhotoFilterOptions: Equatable, Codable, Sendable {
    public var sceneMode: PhotoFilterSceneMode
    public var intensity: PhotoFilterIntensity
    public var ignoreBackgroundFaces: Bool
    public var checkClosedEyes: Bool

    public init(
        sceneMode: PhotoFilterSceneMode = .all,
        intensity: PhotoFilterIntensity = .high,
        ignoreBackgroundFaces: Bool = true,
        checkClosedEyes: Bool = true
    ) {
        self.sceneMode = sceneMode
        self.intensity = intensity
        self.ignoreBackgroundFaces = ignoreBackgroundFaces
        self.checkClosedEyes = checkClosedEyes
    }
}

/// Multi-zone optical sharpness & exposure health metrics for non-portrait / scenic / close-up photos.
public struct LandscapeQualityMetrics: Equatable, Codable, Sendable {
    /// Combined 0...100 scenic sharpness score (top-2 of 5 zones + center).
    public let scenicSharpnessScore: Double
    /// Center region sharpness 0...100.
    public let centerSharpnessScore: Double
    /// Peak sharpness among rule-of-thirds quadrants 0...100 (avoids penalizing empty sky).
    public let peakZoneSharpnessScore: Double
    /// Center-vs-softest-corner sharpness delta (high values indicate shallow DOF / close-up bokeh).
    public let bokehContrast: Double
    /// Average grayscale luminance (0...255) for night/low-light detection.
    public let meanLuma: Double
    /// Fraction of pixels near blown-out white (0...1).
    public let highlightClipRatio: Double
    /// Fraction of pixels near crushed black (0...1).
    public let shadowCrushRatio: Double
    /// Overall quality score 0...100 combining sharpness and exposure health.
    public let overallScore: Double

    public init(
        scenicSharpnessScore: Double,
        centerSharpnessScore: Double,
        peakZoneSharpnessScore: Double,
        bokehContrast: Double = 0,
        meanLuma: Double = 128,
        highlightClipRatio: Double,
        shadowCrushRatio: Double,
        overallScore: Double
    ) {
        self.scenicSharpnessScore = scenicSharpnessScore
        self.centerSharpnessScore = centerSharpnessScore
        self.peakZoneSharpnessScore = peakZoneSharpnessScore
        self.bokehContrast = bokehContrast
        self.meanLuma = meanLuma
        self.highlightClipRatio = highlightClipRatio
        self.shadowCrushRatio = shadowCrushRatio
        self.overallScore = overallScore
    }
}

public struct DetectedFaceFocusResult: Identifiable, Equatable, Sendable {
    public let id: Int
    /// Vision normalized bounding box (origin bottom-left, range 0...1).
    public let normalizedBoundingBox: CGRect
    /// Combined 0...100 focus quality score.
    public let focusScore: Double
    /// Raw optical sharpness score 0...100 (eye-weighted Laplacian + Sobel).
    public let sharpnessScore: Double
    /// Optional Apple Vision capture quality 0...100.
    public let captureQualityScore: Double?
    /// True if eye landmarks indicate eyes are likely closed/blinking.
    public let isEyesClosed: Bool
    /// True if face is tiny relative to frame or primary subject (likely background passerby).
    public let isBackgroundPasserby: Bool
    /// Face bounding box area ratio relative to full image.
    public let areaRatio: Double
    /// High-resolution cropped face JPEG data for Leica-style 1:1 inspection strip.
    public let cropJPEGData: Data?
    /// Archived VNFeaturePrintObservation data for on-device same-person recognition & registration.
    public let featurePrintData: Data?

    public init(
        id: Int,
        normalizedBoundingBox: CGRect,
        focusScore: Double,
        sharpnessScore: Double,
        captureQualityScore: Double?,
        isEyesClosed: Bool,
        isBackgroundPasserby: Bool,
        areaRatio: Double,
        cropJPEGData: Data?,
        featurePrintData: Data? = nil
    ) {
        self.id = id
        self.normalizedBoundingBox = normalizedBoundingBox
        self.focusScore = focusScore
        self.sharpnessScore = sharpnessScore
        self.captureQualityScore = captureQualityScore
        self.isEyesClosed = isEyesClosed
        self.isBackgroundPasserby = isBackgroundPasserby
        self.areaRatio = areaRatio
        self.cropJPEGData = cropJPEGData
        self.featurePrintData = featurePrintData
    }

    /// Evaluates whether this single face passes under the active options.
    public func passes(under options: PhotoFilterOptions) -> Bool {
        if options.checkClosedEyes && isEyesClosed && options.intensity != .low {
            return false
        }
        return focusScore >= options.intensity.facePassThreshold
    }

    /// Converts Vision bottom-left normalized rect to SwiftUI top-left rect within an image display rect.
    public func displayRect(in imageRect: CGRect) -> CGRect {
        let x = imageRect.minX + normalizedBoundingBox.minX * imageRect.width
        let y = imageRect.minY + (1.0 - normalizedBoundingBox.maxY) * imageRect.height
        let w = normalizedBoundingBox.width * imageRect.width
        let h = normalizedBoundingBox.height * imageRect.height
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// User-registered person profile for batch face recognition & filtering.
public struct RegisteredPersonProfile: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var avatarJPEGData: Data
    public var featurePrints: [Data]
    /// Feature prints explicitly marked by the user as "NOT this person" to prevent recurring false matches.
    public var negativeFeaturePrints: [Data]
    /// Specific `"assetUUID#faceID"` keys explicitly rejected for this person.
    public var rejectedFaceKeys: Set<String>
    /// Specific `"assetUUID#faceID"` keys explicitly confirmed as this person by the user.
    public var confirmedFaceKeys: Set<String>
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        avatarJPEGData: Data,
        featurePrints: [Data],
        negativeFeaturePrints: [Data] = [],
        rejectedFaceKeys: Set<String> = [],
        confirmedFaceKeys: Set<String> = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.avatarJPEGData = avatarJPEGData
        self.featurePrints = featurePrints
        self.negativeFeaturePrints = negativeFeaturePrints
        self.rejectedFaceKeys = rejectedFaceKeys
        self.confirmedFaceKeys = confirmedFaceKeys
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, avatarJPEGData, featurePrints
        case negativeFeaturePrints, rejectedFaceKeys, confirmedFaceKeys
        case createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        avatarJPEGData = try c.decode(Data.self, forKey: .avatarJPEGData)
        featurePrints = try c.decode([Data].self, forKey: .featurePrints)
        negativeFeaturePrints = try c.decodeIfPresent([Data].self, forKey: .negativeFeaturePrints) ?? []
        rejectedFaceKeys = try c.decodeIfPresent(Set<String>.self, forKey: .rejectedFaceKeys) ?? []
        confirmedFaceKeys = try c.decodeIfPresent(Set<String>.self, forKey: .confirmedFaceKeys) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public struct FaceMatchResult: Equatable, Sendable {
    public let personID: UUID
    public let personName: String
    public let distance: Float
    public let isUserConfirmed: Bool

    public init(
        personID: UUID,
        personName: String,
        distance: Float,
        isUserConfirmed: Bool = false
    ) {
        self.personID = personID
        self.personName = personName
        self.distance = distance
        self.isUserConfirmed = isUserConfirmed
    }

    public var confidenceLabel: String {
        if isUserConfirmed { return "已确认" }
        return distance < 0.43 ? "高置信" : "待确认"
    }
}

/// On-device face similarity matcher powered by Apple Vision VNFeaturePrintObservation.
public enum FaceIdentityMatcher {
    /// Tighter default Euclidean feature-print distance threshold to prevent cross-person false positives.
    public static let defaultMatchThreshold: Float = 0.50
    /// Minimum distance gap required between top-1 and top-2 candidates to avoid ambiguous misattribution.
    public static let minMarginBetweenTopTwo: Float = 0.055

    public static func faceKey(assetID: UUID, faceID: Int) -> String {
        "\(assetID.uuidString)#\(faceID)"
    }

    public static func computeDistance(between dataA: Data, and dataB: Data) -> Float? {
        guard let obsA = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: dataA),
              let obsB = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: dataB) else {
            return nil
        }
        var distance: Float = .greatestFiniteMagnitude
        do {
            try obsA.computeDistance(&distance, to: obsB)
            return distance
        } catch {
            return nil
        }
    }

    public static func bestMatch(
        for face: DetectedFaceFocusResult,
        assetID: UUID? = nil,
        in profiles: [RegisteredPersonProfile],
        threshold: Float = defaultMatchThreshold
    ) -> FaceMatchResult? {
        guard !profiles.isEmpty else { return nil }

        let key = assetID.map { faceKey(assetID: $0, faceID: face.id) }

        // 1. Honor explicit user confirmation first (always wins without drift).
        if let key {
            for profile in profiles where profile.confirmedFaceKeys.contains(key) {
                return FaceMatchResult(
                    personID: profile.id,
                    personName: profile.name,
                    distance: 0.0,
                    isUserConfirmed: true
                )
            }
        }

        guard let targetData = face.featurePrintData,
              let targetObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: targetData) else {
            return nil
        }

        var candidates: [(profile: RegisteredPersonProfile, distance: Float)] = []
        candidates.reserveCapacity(profiles.count)

        for profile in profiles {
            // 2. Respect explicit user rejection for this specific face.
            if let key, profile.rejectedFaceKeys.contains(key) {
                continue
            }

            var minPosDist: Float = .greatestFiniteMagnitude
            for sampleData in profile.featurePrints {
                guard let sampleObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: sampleData) else {
                    continue
                }
                var dist: Float = .greatestFiniteMagnitude
                if (try? targetObs.computeDistance(&dist, to: sampleObs)) != nil, dist < minPosDist {
                    minPosDist = dist
                }
            }
            guard minPosDist < threshold else { continue }

            // 3. Reject if face is close to any negative sample marked "NOT this person".
            if !profile.negativeFeaturePrints.isEmpty {
                var minNegDist: Float = .greatestFiniteMagnitude
                for negData in profile.negativeFeaturePrints {
                    guard let negObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: negData) else {
                        continue
                    }
                    var dist: Float = .greatestFiniteMagnitude
                    if (try? targetObs.computeDistance(&dist, to: negObs)) != nil, dist < minNegDist {
                        minNegDist = dist
                    }
                }
                if minNegDist < minPosDist + 0.04 || minNegDist < 0.36 {
                    continue
                }
            }

            candidates.append((profile, minPosDist))
        }

        guard !candidates.isEmpty else { return nil }
        candidates.sort { $0.distance < $1.distance }

        let top = candidates[0]
        // 4. Ambiguity guard: if top-1 and top-2 are too close and top-1 isn't ultra-confident, leave unassigned.
        if candidates.count >= 2 {
            let runnerUp = candidates[1]
            if (runnerUp.distance - top.distance) < minMarginBetweenTopTwo && top.distance > 0.36 {
                return nil
            }
        }

        return FaceMatchResult(
            personID: top.profile.id,
            personName: top.profile.name,
            distance: top.distance,
            isUserConfirmed: false
        )
    }

    /// Counts how many other faces across all analyzed photos closely match a given face.
    public static func countSimilarFaces(
        to referenceFace: DetectedFaceFocusResult,
        in results: [PhotoFocusAnalysisResult],
        threshold: Float = defaultMatchThreshold
    ) -> Int {
        guard let refData = referenceFace.featurePrintData,
              let refObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: refData) else {
            return 0
        }
        var matches = 0
        for result in results {
            for face in result.faces {
                guard let candData = face.featurePrintData,
                      let candObs = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: candData) else {
                    continue
                }
                var dist: Float = .greatestFiniteMagnitude
                if (try? refObs.computeDistance(&dist, to: candObs)) != nil, dist < threshold {
                    matches += 1
                    break // count at most once per photo
                }
            }
        }
        return matches
    }
}

/// Rich on-device scene & subject recognition tag displayed on each photo for visual clarity and trust.
public enum PhotoSceneTag: String, Equatable, Codable, Sendable {
    case portrait
    case groupPortrait
    case closeUp
    case landscape
    case architecture
    case food
    case pet
    case night
    case street
    case scene

    public var label: String {
        switch self {
        case .portrait: "人像"
        case .groupPortrait: "合影"
        case .closeUp: "特写"
        case .landscape: "风景"
        case .architecture: "建筑"
        case .food: "美食"
        case .pet: "宠物"
        case .night: "夜景"
        case .street: "街拍"
        case .scene: "场景"
        }
    }

    public var iconName: String {
        switch self {
        case .portrait: "person.fill"
        case .groupPortrait: "person.2.fill"
        case .closeUp: "camera.macro"
        case .landscape: "mountain.2.fill"
        case .architecture: "building.2.fill"
        case .food: "fork.knife"
        case .pet: "pawprint.fill"
        case .night: "moon.stars.fill"
        case .street: "road.lanes"
        case .scene: "photo.fill"
        }
    }
}

public enum PhotoEvaluatedCategory: String, Equatable, Sendable {
    case portrait
    case landscape

    public var label: String {
        switch self {
        case .portrait: "人像"
        case .landscape: "风景"
        }
    }
}

public struct PhotoFilterDecision: Equatable, Sendable {
    public let passed: Bool
    public let reason: String
    public let headlineScore: Double
    public let evaluatedCategory: PhotoEvaluatedCategory
    public let sceneTag: PhotoSceneTag
    public let secondaryTags: [String]
    public let evaluatedFaceCount: Int
    public let sharpFaceCount: Int
    public let closedEyeCount: Int
    public let ignoredBackgroundCount: Int

    public init(
        passed: Bool,
        reason: String,
        headlineScore: Double,
        evaluatedCategory: PhotoEvaluatedCategory = .landscape,
        sceneTag: PhotoSceneTag = .scene,
        secondaryTags: [String] = [],
        evaluatedFaceCount: Int,
        sharpFaceCount: Int,
        closedEyeCount: Int,
        ignoredBackgroundCount: Int
    ) {
        self.passed = passed
        self.reason = reason
        self.headlineScore = headlineScore
        self.evaluatedCategory = evaluatedCategory
        self.sceneTag = sceneTag
        self.secondaryTags = secondaryTags
        self.evaluatedFaceCount = evaluatedFaceCount
        self.sharpFaceCount = sharpFaceCount
        self.closedEyeCount = closedEyeCount
        self.ignoredBackgroundCount = ignoredBackgroundCount
    }
}

public struct PhotoFocusAnalysisResult: Equatable, Sendable {
    public let assetID: UUID
    public let hasHumanSubject: Bool
    public let faces: [DetectedFaceFocusResult]
    public let globalSharpnessScore: Double
    public let landscapeMetrics: LandscapeQualityMetrics
    public let detectedSceneTag: PhotoSceneTag
    public let secondaryTags: [String]

    public init(
        assetID: UUID,
        hasHumanSubject: Bool,
        faces: [DetectedFaceFocusResult],
        globalSharpnessScore: Double,
        landscapeMetrics: LandscapeQualityMetrics? = nil,
        detectedSceneTag: PhotoSceneTag = .scene,
        secondaryTags: [String] = []
    ) {
        self.assetID = assetID
        self.hasHumanSubject = hasHumanSubject
        self.faces = faces
        self.globalSharpnessScore = globalSharpnessScore
        self.landscapeMetrics = landscapeMetrics ?? LandscapeQualityMetrics(
            scenicSharpnessScore: globalSharpnessScore,
            centerSharpnessScore: globalSharpnessScore,
            peakZoneSharpnessScore: globalSharpnessScore,
            highlightClipRatio: 0,
            shadowCrushRatio: 0,
            overallScore: globalSharpnessScore
        )
        self.detectedSceneTag = detectedSceneTag
        self.secondaryTags = secondaryTags
    }

    /// True if this photo qualifies as a portrait under the current passerby setting.
    public func isPortraitPhoto(ignoreBackgroundFaces: Bool) -> Bool {
        if !activeFaces(ignoreBackgroundFaces: ignoreBackgroundFaces).isEmpty {
            return true
        }
        return hasHumanSubject
    }

    public func activeFaces(ignoreBackgroundFaces: Bool) -> [DetectedFaceFocusResult] {
        if ignoreBackgroundFaces {
            let primary = faces.filter { !$0.isBackgroundPasserby }
            if primary.isEmpty && !faces.isEmpty {
                return [faces[0]]
            }
            return primary
        }
        return faces
    }

    public func evaluate(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        switch options.sceneMode {
        case .portrait:
            return evaluatePortrait(with: options)
        case .landscape:
            return evaluateLandscape(with: options)
        case .all:
            let subjectFaces = activeFaces(ignoreBackgroundFaces: options.ignoreBackgroundFaces)
            if !subjectFaces.isEmpty {
                return evaluatePortrait(with: options)
            } else {
                return evaluateLandscape(with: options)
            }
        }
    }

    private func evaluatePortrait(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        let active = activeFaces(ignoreBackgroundFaces: options.ignoreBackgroundFaces)
        let ignoredCount = max(0, faces.count - active.count)

        if !active.isEmpty {
            let passingFaces = active.filter { $0.passes(under: options) }
            let closedCount = active.filter(\.isEyesClosed).count
            let minScore = active.map(\.focusScore).min() ?? 0
            let maxScore = active.map(\.focusScore).max() ?? 0
            let avgScore = active.map(\.focusScore).reduce(0, +) / Double(active.count)
            let portraitTag: PhotoSceneTag = active.count >= 2 ? .groupPortrait : .portrait

            switch options.intensity {
            case .high:
                let allPassed = passingFaces.count == active.count
                let reason: String
                if allPassed {
                    reason = "全员合焦 (\(passingFaces.count)/\(active.count) 张人脸清晰)"
                } else if options.checkClosedEyes && closedCount > 0 {
                    reason = "检测到 \(closedCount) 人闭眼，未通过高强度筛选"
                } else {
                    reason = "仅 \(passingFaces.count)/\(active.count) 张人脸合焦（跑焦未过）"
                }
                return PhotoFilterDecision(
                    passed: allPassed,
                    reason: reason,
                    headlineScore: minScore,
                    evaluatedCategory: .portrait,
                    sceneTag: portraitTag,
                    secondaryTags: secondaryTags,
                    evaluatedFaceCount: active.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )

            case .medium:
                let anyPassed = !passingFaces.isEmpty
                let reason: String
                if anyPassed {
                    reason = "主脸合焦 (\(passingFaces.count)/\(active.count) 张人脸清晰)"
                } else if options.checkClosedEyes && closedCount == active.count {
                    reason = "检测到人物闭眼，建议复核"
                } else {
                    reason = "人脸跑焦 · 最高清晰度 \(Int(maxScore.rounded())) 分"
                }
                return PhotoFilterDecision(
                    passed: anyPassed,
                    reason: reason,
                    headlineScore: maxScore,
                    evaluatedCategory: .portrait,
                    sceneTag: portraitTag,
                    secondaryTags: secondaryTags,
                    evaluatedFaceCount: active.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )

            case .low:
                let bestSignal = max(maxScore, globalSharpnessScore)
                let passed = bestSignal >= options.intensity.facePassThreshold
                let reason = passed
                    ? "人像清晰度可用 (\(Int(bestSignal.rounded())) 分)"
                    : "严重跑焦或手抖模糊 (\(Int(bestSignal.rounded())) 分)"
                return PhotoFilterDecision(
                    passed: passed,
                    reason: reason,
                    headlineScore: avgScore > 0 ? max(avgScore, bestSignal) : bestSignal,
                    evaluatedCategory: .portrait,
                    sceneTag: portraitTag,
                    secondaryTags: secondaryTags,
                    evaluatedFaceCount: active.count,
                    sharpFaceCount: passingFaces.count,
                    closedEyeCount: closedCount,
                    ignoredBackgroundCount: ignoredCount
                )
            }
        }

        // No face detected -> NEVER falsely label as "人像"; use real detected scene tag
        let fallbackTag: PhotoSceneTag = (detectedSceneTag == .portrait || detectedSceneTag == .groupPortrait) ? .scene : detectedSceneTag
        let passed = globalSharpnessScore >= options.intensity.landscapePassThreshold
        let subjectPrefix = hasHumanSubject ? "背影/远景" : fallbackTag.label
        let reason = passed
            ? "\(subjectPrefix) · 主体合焦 (\(Int(globalSharpnessScore.rounded())) 分)"
            : "\(subjectPrefix) · 画面跑焦偏糊 (\(Int(globalSharpnessScore.rounded())) 分)"
        return PhotoFilterDecision(
            passed: passed,
            reason: reason,
            headlineScore: globalSharpnessScore,
            evaluatedCategory: .landscape,
            sceneTag: fallbackTag,
            secondaryTags: secondaryTags,
            evaluatedFaceCount: 0,
            sharpFaceCount: 0,
            closedEyeCount: 0,
            ignoredBackgroundCount: 0
        )
    }

    private func evaluateLandscape(with options: PhotoFilterOptions) -> PhotoFilterDecision {
        let m = landscapeMetrics
        let threshold = options.intensity.landscapePassThreshold
        let nonPortraitTag: PhotoSceneTag = (detectedSceneTag == .portrait || detectedSceneTag == .groupPortrait) ? .scene : detectedSceneTag
        let tagLabel = nonPortraitTag.label
        // For close-up shots with shallow DOF bokeh, weight center/peak focus more strongly
        let effectiveSharpness = nonPortraitTag == .closeUp
            ? max(m.scenicSharpnessScore, m.centerSharpnessScore * 0.72 + m.peakZoneSharpnessScore * 0.28)
            : m.scenicSharpnessScore

        switch options.intensity {
        case .high:
            let severelyBlown = m.highlightClipRatio > 0.22
            let severelyCrushed = nonPortraitTag == .night ? (m.shadowCrushRatio > 0.55) : (m.shadowCrushRatio > 0.30)
            let sharpEnough = effectiveSharpness >= threshold && m.overallScore >= (threshold - 4.0)
            let passed = sharpEnough && !severelyBlown && !severelyCrushed
            let reason: String
            if passed {
                reason = "\(tagLabel)主体锐利清晰 · \(Int(effectiveSharpness.rounded())) 分"
            } else if !sharpEnough {
                reason = "\(tagLabel)主体偏糊/跑焦 (\(Int(effectiveSharpness.rounded())) 分)"
            } else if severelyBlown {
                reason = "高光大面积过曝 (\(Int((m.highlightClipRatio * 100).rounded()))%)"
            } else {
                reason = "暗部大面积欠曝死黑 (\(Int((m.shadowCrushRatio * 100).rounded()))%)"
            }
            return PhotoFilterDecision(
                passed: passed,
                reason: reason,
                headlineScore: nonPortraitTag == .closeUp ? max(m.overallScore, effectiveSharpness) : m.overallScore,
                evaluatedCategory: .landscape,
                sceneTag: nonPortraitTag,
                secondaryTags: secondaryTags,
                evaluatedFaceCount: 0,
                sharpFaceCount: 0,
                closedEyeCount: 0,
                ignoredBackgroundCount: 0
            )

        case .medium:
            let passed = effectiveSharpness >= threshold
            let reason = passed
                ? "\(tagLabel)合焦清晰 · 锐度 \(Int(effectiveSharpness.rounded())) 分"
                : "\(tagLabel)画面跑焦偏软 (\(Int(effectiveSharpness.rounded())) 分)"
            return PhotoFilterDecision(
                passed: passed,
                reason: reason,
                headlineScore: effectiveSharpness,
                evaluatedCategory: .landscape,
                sceneTag: nonPortraitTag,
                secondaryTags: secondaryTags,
                evaluatedFaceCount: 0,
                sharpFaceCount: 0,
                closedEyeCount: 0,
                ignoredBackgroundCount: 0
            )

        case .low:
            let bestScore = max(effectiveSharpness, m.peakZoneSharpnessScore)
            let passed = bestScore >= threshold
            let reason = passed
                ? "\(tagLabel)清晰度可用 (\(Int(bestScore.rounded())) 分)"
                : "严重手抖或明显失焦 (\(Int(bestScore.rounded())) 分)"
            return PhotoFilterDecision(
                passed: passed,
                reason: reason,
                headlineScore: bestScore,
                evaluatedCategory: .landscape,
                sceneTag: nonPortraitTag,
                secondaryTags: secondaryTags,
                evaluatedFaceCount: 0,
                sharpFaceCount: 0,
                closedEyeCount: 0,
                ignoredBackgroundCount: 0
            )
        }
    }
}

/// Fast on-device portrait detection result used by "人像特挑" (Portrait Quick-Pick).
public struct QuickPortraitDetectionResult: Equatable, Sendable {
    public let isPortrait: Bool
    public let faceCount: Int
    public let largestFaceAreaRatio: Double
    public let hasHumanBody: Bool

    public init(
        isPortrait: Bool,
        faceCount: Int,
        largestFaceAreaRatio: Double,
        hasHumanBody: Bool
    ) {
        self.isPortrait = isPortrait
        self.faceCount = faceCount
        self.largestFaceAreaRatio = largestFaceAreaRatio
        self.hasHumanBody = hasHumanBody
    }
}

/// High-precision on-device Vision + Optical Sharpness photo culling engine.
/// Designed to run off the main actor inside bounded concurrency TaskGroups.
public struct PhotoFocusCullingEngine: Sendable {
    public init() {}

    /// Ultra-fast on-device portrait detector for "人像特挑" on large batches (640px thumbnails).
    /// Uses VNDetectFaceRectanglesRequest (plus optional human-body fallback for back-view portraits)
    /// and ignores tiny distant passersby so wide street/landscape shots are not misclassified.
    public func quickDetectPortrait(
        cgImage: CGImage,
        ignoreTinyPassersby: Bool = true,
        includeBackViewHumans: Bool = false
    ) -> QuickPortraitDetectionResult {
        autoreleasepool {
            guard cgImage.width >= 32, cgImage.height >= 32 else {
                return QuickPortraitDetectionResult(
                    isPortrait: false,
                    faceCount: 0,
                    largestFaceAreaRatio: 0,
                    hasHumanBody: false
                )
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let faceReq = VNDetectFaceRectanglesRequest()
            try? handler.perform([faceReq])

            let faces = (faceReq.results ?? []).filter {
                $0.boundingBox.width > 0.002 && $0.boundingBox.height > 0.002
            }
            let largestArea = faces.map { Double($0.boundingBox.width * $0.boundingBox.height) }.max() ?? 0.0
            let minAreaThreshold = ignoreTinyPassersby ? 0.0045 : 0.0015

            if !faces.isEmpty && largestArea >= minAreaThreshold {
                return QuickPortraitDetectionResult(
                    isPortrait: true,
                    faceCount: faces.count,
                    largestFaceAreaRatio: largestArea,
                    hasHumanBody: true
                )
            }

            if includeBackViewHumans {
                let humanReq = VNDetectHumanRectanglesRequest()
                humanReq.upperBodyOnly = false
                try? handler.perform([humanReq])
                let prominentHuman = (humanReq.results ?? []).contains { obs in
                    obs.confidence >= 0.65 && Double(obs.boundingBox.width * obs.boundingBox.height) >= 0.04
                }
                if prominentHuman {
                    return QuickPortraitDetectionResult(
                        isPortrait: true,
                        faceCount: 0,
                        largestFaceAreaRatio: largestArea,
                        hasHumanBody: true
                    )
                }
            }

            return QuickPortraitDetectionResult(
                isPortrait: false,
                faceCount: faces.count,
                largestFaceAreaRatio: largestArea,
                hasHumanBody: false
            )
        }
    }

    /// Runs on-device Vision + optical sharpness & scene analysis.
    /// Set `includeForegroundMask = false` for a fast preliminary pass (skips neural foreground segmentation).
    public func analyze(
        cgImage: CGImage,
        assetID: UUID,
        includeForegroundMask: Bool = true
    ) -> PhotoFocusAnalysisResult {
        autoreleasepool {
            let width = cgImage.width
            let height = cgImage.height
            guard width >= 16, height >= 16 else {
                return PhotoFocusAnalysisResult(
                    assetID: assetID,
                    hasHumanSubject: false,
                    faces: [],
                    globalSharpnessScore: 0
                )
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            let landmarksReq = VNDetectFaceLandmarksRequest()
            let qualityReq = VNDetectFaceCaptureQualityRequest()
            let classifyReq = VNClassifyImageRequest()

            do {
                try handler.perform([landmarksReq, qualityReq, classifyReq])
            } catch {
                let rectReq = VNDetectFaceRectanglesRequest()
                try? handler.perform([rectReq, classifyReq])
            }

            let landmarkFaces = (landmarksReq.results ?? [])
                .filter { $0.boundingBox.width > 0.002 && $0.boundingBox.height > 0.002 }
                .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }

            let qualityFaces = qualityReq.results ?? []
            let classifications = (classifyReq.results ?? []).filter { $0.confidence >= 0.20 }

            // Compute multi-zone sharpness, shallow-DOF bokeh contrast, luma & exposure health
            let landscapeMetrics = computeLandscapeMetrics(in: cgImage)
            let globalSharpness = landscapeMetrics.scenicSharpnessScore

            if landmarkFaces.isEmpty {
                let humanReq = VNDetectHumanRectanglesRequest()
                humanReq.upperBodyOnly = false
                try? handler.perform([humanReq])
                let hasHuman = (humanReq.results ?? []).contains { $0.confidence >= 0.55 }
                let foregroundSummary = detectForegroundSubject(
                    using: handler,
                    includeForegroundMask: includeForegroundMask
                )
                let sceneClassification = classifySceneTag(
                    observations: classifications,
                    metrics: landscapeMetrics,
                    faceCount: 0,
                    foreground: foregroundSummary
                )
                return PhotoFocusAnalysisResult(
                    assetID: assetID,
                    hasHumanSubject: hasHuman,
                    faces: [],
                    globalSharpnessScore: globalSharpness,
                    landscapeMetrics: landscapeMetrics,
                    detectedSceneTag: sceneClassification.tag,
                    secondaryTags: sceneClassification.cues
                )
            }

            let topFaces = Array(landmarkFaces.prefix(10))
            let largestArea = Double(topFaces[0].boundingBox.width * topFaces[0].boundingBox.height)
            var faceResults: [DetectedFaceFocusResult] = []
            faceResults.reserveCapacity(topFaces.count)

            for (index, face) in topFaces.enumerated() {
                let box = face.boundingBox
                let areaRatio = Double(box.width * box.height)
                let isPasserby = (areaRatio < 0.0045) || (topFaces.count > 1 && areaRatio < largestArea * 0.20)

                let matchedQuality: Double? = bestMatchingQuality(for: box, in: qualityFaces).map { Double($0) * 100.0 }
                let faceSharpness = computeFaceSharpness(in: cgImage, face: face)
                let eyesClosed = detectClosedEyes(face: face)

                let combinedScore: Double
                if let q = matchedQuality {
                    combinedScore = min(100.0, max(0.0, faceSharpness * 0.78 + q * 0.22))
                } else {
                    combinedScore = faceSharpness
                }

                // Extract Leica-style 1:1 face crop + tight face CGImage for Vision FeaturePrint identity embedding
                let cropResult = makeFaceCropAndFeaturePrint(from: cgImage, normalizedBox: box, maxSide: 260)

                faceResults.append(DetectedFaceFocusResult(
                    id: index + 1,
                    normalizedBoundingBox: box,
                    focusScore: combinedScore,
                    sharpnessScore: faceSharpness,
                    captureQualityScore: matchedQuality,
                    isEyesClosed: eyesClosed,
                    isBackgroundPasserby: isPasserby,
                    areaRatio: areaRatio,
                    cropJPEGData: cropResult.jpegData,
                    featurePrintData: cropResult.featurePrintData
                ))
            }

            let nonPasserbyCount = faceResults.filter { !$0.isBackgroundPasserby }.count
            let sceneClassification = classifySceneTag(
                observations: classifications,
                metrics: landscapeMetrics,
                faceCount: max(1, nonPasserbyCount),
                foreground: nil
            )

            return PhotoFocusAnalysisResult(
                assetID: assetID,
                hasHumanSubject: true,
                faces: faceResults,
                globalSharpnessScore: globalSharpness,
                landscapeMetrics: landscapeMetrics,
                detectedSceneTag: sceneClassification.tag,
                secondaryTags: sceneClassification.cues
            )
        }
    }

    // MARK: - Neural Foreground Subject & Objectness Saliency (Distinguishes Object Close-Up vs Wide Scene)

    private struct ForegroundSubjectSummary: Sendable {
        let instanceCount: Int
        let foregroundCoverage: Double
        let foregroundSpanW: Double
        let foregroundSpanH: Double
        let primarySalientArea: Double
        let primarySalientConfidence: Float

        /// True when Vision's neural foreground mask isolates 1-4 distinct object(s) occupying a clear subject footprint
        /// rather than an empty wide vista or an edge-to-edge wall/scene.
        var isIsolatedForegroundObject: Bool {
            guard instanceCount >= 1 && instanceCount <= 4 else { return false }
            let spansEntireFrame = foregroundSpanW > 0.94 && foregroundSpanH > 0.94 && foregroundCoverage > 0.68
            return foregroundCoverage >= 0.05 && foregroundCoverage <= 0.76 && !spansEntireFrame
        }

        /// True when objectness saliency finds a prominent single focal object.
        var hasProminentSalientObject: Bool {
            primarySalientConfidence >= 0.45 && primarySalientArea >= 0.06 && primarySalientArea <= 0.74
        }
    }

    private func detectForegroundSubject(
        using handler: VNImageRequestHandler,
        includeForegroundMask: Bool = true
    ) -> ForegroundSubjectSummary {
        var instanceCount = 0
        var coverage = 0.0
        var spanW = 0.0
        var spanH = 0.0

        if includeForegroundMask {
            let fgReq = VNGenerateForegroundInstanceMaskRequest()
            if (try? handler.perform([fgReq])) != nil,
               let obs = fgReq.results?.first {
                instanceCount = obs.allInstances.count
                if instanceCount > 0 {
                    let maskBuffer = obs.instanceMask
                    CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }

                    let maskW = CVPixelBufferGetWidth(maskBuffer)
                    let maskH = CVPixelBufferGetHeight(maskBuffer)
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
                    if maskW > 0, maskH > 0, let base = CVPixelBufferGetBaseAddress(maskBuffer) {
                        let ptr = base.assumingMemoryBound(to: UInt8.self)
                        let stepX = max(1, maskW / 48)
                        let stepY = max(1, maskH / 48)
                        var totalSamples = 0
                        var fgSamples = 0
                        var minX = maskW
                        var maxX = 0
                        var minY = maskH
                        var maxY = 0
                        var y = 0
                        while y < maskH {
                            let rowOffset = y * bytesPerRow
                            var x = 0
                            while x < maskW {
                                totalSamples += 1
                                if ptr[rowOffset + x] != 0 {
                                    fgSamples += 1
                                    if x < minX { minX = x }
                                    if x > maxX { maxX = x }
                                    if y < minY { minY = y }
                                    if y > maxY { maxY = y }
                                }
                                x += stepX
                            }
                            y += stepY
                        }
                        if totalSamples > 0, fgSamples > 0 {
                            coverage = Double(fgSamples) / Double(totalSamples)
                            spanW = Double(maxX - minX) / Double(maskW)
                            spanH = Double(maxY - minY) / Double(maskH)
                        }
                    }
                }
            }
        }

        var maxArea = 0.0
        var bestConf: Float = 0
        let objReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        if (try? handler.perform([objReq])) != nil,
           let objects = objReq.results?.first?.salientObjects {
            for obj in objects {
                let area = Double(obj.boundingBox.width * obj.boundingBox.height)
                if area > maxArea {
                    maxArea = area
                    bestConf = obj.confidence
                }
            }
        }

        return ForegroundSubjectSummary(
            instanceCount: instanceCount,
            foregroundCoverage: coverage,
            foregroundSpanW: spanW,
            foregroundSpanH: spanH,
            primarySalientArea: maxArea,
            primarySalientConfidence: bestConf
        )
    }

    // MARK: - On-Device Scene & Subject Recognition (Foreground Subject + Saliency + Vision Classifier + Radial Bokeh)

    private func classifySceneTag(
        observations: [VNClassificationObservation],
        metrics: LandscapeQualityMetrics,
        faceCount: Int,
        foreground: ForegroundSubjectSummary?
    ) -> (tag: PhotoSceneTag, cues: [String]) {
        var cues: [String] = []
        if metrics.bokehContrast >= 20 && metrics.centerSharpnessScore >= 52 {
            cues.append("浅景深")
        }
        if metrics.meanLuma < 56 {
            cues.append("暗光")
        }
        if metrics.highlightClipRatio > 0.14 {
            cues.append("大光比")
        }

        if faceCount >= 2 {
            return (.groupPortrait, Array((["多人同框"] + cues).prefix(2)))
        } else if faceCount == 1 {
            return (.portrait, Array(cues.prefix(2)))
        }

        func maxScore(matching keywords: [String]) -> Float {
            var best: Float = 0
            for obs in observations {
                let id = obs.identifier.lowercased()
                if keywords.contains(where: { id.contains($0) }) {
                    if obs.confidence > best { best = obs.confidence }
                }
            }
            return best
        }

        // 1. High-specificity standalone subjects (Pets & Food)
        let petScore = maxScore(matching: ["cat", "dog", "puppy", "kitten", "pet", "animal", "bird", "horse", "wildlife", "mammal", "fox", "deer", "rabbit"])
        if petScore >= 0.34 {
            return (.pet, Array(cues.prefix(2)))
        }

        let foodScore = maxScore(matching: ["food", "dish", "meal", "dessert", "cake", "pastry", "coffee", "drink", "beverage", "tea", "wine", "cocktail", "fruit", "salad", "sushi", "noodle", "ramen", "pizza", "burger", "bread"])
        if foodScore >= 0.34 {
            return (.food, Array(cues.prefix(2)))
        }

        // 2. Compete Wide-Scene Evidence vs Object/Close-Up Evidence
        let landscapeScore = maxScore(matching: ["landscape", "mountain", "hill", "peak", "sky", "cloud", "ocean", "sea", "beach", "coast", "lake", "river", "waterfall", "forest", "woodland", "meadow", "valley", "desert", "snow", "glacier", "sunset", "sunrise", "horizon", "scenery", "vista", "panoramic", "aerial", "nature"])
        let archScore = maxScore(matching: ["architecture", "building", "skyscraper", "tower", "bridge", "cathedral", "church", "temple", "palace", "castle", "monument", "cityscape", "skyline", "urban", "interior", "hall", "museum", "staircase", "room", "plaza", "stadium"])
        let streetScore = maxScore(matching: ["street", "road", "crosswalk", "traffic", "alley", "sidewalk", "storefront", "highway", "avenue", "downtown", "subway", "station"])
        let nightScore = maxScore(matching: ["night", "fireworks", "neon", "star", "moon", "aurora", "milky_way", "nightscape"])
        let wideSceneScore = max(landscapeScore, max(archScore, streetScore))

        // Broad physical-object / close-up labels (intentionally excluding outdoor trees/forest/park/plant)
        let objectLabelScore = maxScore(matching: [
            "macro", "still_life", "close_up", "product", "gadget", "device", "electronics",
            "camera", "lens", "watch", "clock", "jewelry", "ring", "necklace", "bracelet",
            "glasses", "sunglasses", "eyewear", "cup", "mug", "teacup", "bottle", "glass", "vase",
            "ceramic", "pottery", "bowl", "plate", "tableware", "cutlery", "book", "notebook", "pen",
            "toy", "figurine", "doll", "plush", "shoe", "sneaker", "boot", "bag", "handbag", "backpack",
            "wallet", "hat", "cap", "perfume", "cosmetics", "lipstick", "headphone", "earphone",
            "speaker", "microphone", "keyboard", "mouse", "laptop", "phone", "smartphone", "tablet",
            "controller", "guitar", "instrument", "flower", "blossom", "petal", "bouquet", "succulent",
            "cactus", "potted_plant", "insect", "butterfly", "shell", "coin", "key", "tool",
            "lamp", "candle", "sculpture", "statue", "ornament", "craft", "steering_wheel", "wheel"
        ])

        let hasIsolatedFG = foreground?.isIsolatedForegroundObject ?? false
        let fgCoverage = foreground?.foregroundCoverage ?? 0
        let hasSalientObj = foreground?.hasProminentSalientObject ?? false
        let hasTrueRadialBokeh = metrics.centerSharpnessScore >= 56 && metrics.bokehContrast >= 20

        func resolveWideSceneTag() -> PhotoSceneTag {
            if nightScore >= 0.24 || (metrics.meanLuma < 48 && metrics.highlightClipRatio > 0.005) {
                return .night
            }
            let best = max(landscapeScore, max(archScore, streetScore))
            if best < 0.22 {
                return .scene
            }
            if archScore >= landscapeScore && archScore >= streetScore {
                return .architecture
            }
            if streetScore >= landscapeScore && streetScore >= archScore {
                return .street
            }
            return .landscape
        }

        // 3. Strong Wide-Scene Guard: if the frame clearly depicts a wide vista/sky/architecture/street,
        // ONLY allow Close-Up when there is an unmistakable hero foreground object + object label or true radial bokeh.
        if wideSceneScore >= 0.42 {
            let unmistakableForegroundHero = hasIsolatedFG && fgCoverage >= 0.16 && (objectLabelScore >= 0.28 || hasTrueRadialBokeh)
            if !unmistakableForegroundHero {
                return (resolveWideSceneTag(), Array(cues.prefix(2)))
            }
        }

        // 4. Object Close-Up Detection (covers arbitrary physical items via Neural Foreground Mask + Objectness Saliency)
        let isNeuralObjectCloseUp = hasIsolatedFG && wideSceneScore < 0.50 && (
            objectLabelScore >= 0.18 ||
            hasSalientObj ||
            hasTrueRadialBokeh ||
            (fgCoverage >= 0.12 && fgCoverage <= 0.68 && wideSceneScore < 0.34)
        )
        let isExplicitObjectLabel = objectLabelScore >= 0.30 && objectLabelScore >= wideSceneScore
        let isSalientObjectCloseUp = hasSalientObj && wideSceneScore < 0.34 && (foreground?.primarySalientArea ?? 0) >= 0.10
        let isStrongOpticalCloseUp = hasTrueRadialBokeh && metrics.bokehContrast >= 24 && wideSceneScore < 0.36

        if isNeuralObjectCloseUp || isExplicitObjectLabel || isSalientObjectCloseUp || isStrongOpticalCloseUp {
            if hasTrueRadialBokeh && !cues.contains("浅景深") {
                cues.insert("浅景深", at: 0)
            }
            return (.closeUp, Array(cues.prefix(2)))
        }

        // 5. Fallback to Wide Scene / Specific Scene Tag
        return (resolveWideSceneTag(), Array(cues.prefix(2)))
    }

    // MARK: - Landscape Multi-Zone Sharpness & Exposure Health

    private func computeLandscapeMetrics(in cgImage: CGImage) -> LandscapeQualityMetrics {
        let w = Double(cgImage.width)
        let h = Double(cgImage.height)

        // 5 evaluation zones: center + 4 rule-of-thirds quadrants (avoids empty sky dragging down score)
        let centerRect = CGRect(x: w * 0.25, y: h * 0.25, width: w * 0.50, height: h * 0.50)
        let topLeft = CGRect(x: w * 0.08, y: h * 0.10, width: w * 0.38, height: h * 0.36)
        let topRight = CGRect(x: w * 0.54, y: h * 0.10, width: w * 0.38, height: h * 0.36)
        let bottomLeft = CGRect(x: w * 0.08, y: h * 0.52, width: w * 0.38, height: h * 0.38)
        let bottomRight = CGRect(x: w * 0.54, y: h * 0.52, width: w * 0.38, height: h * 0.38)

        let centerScore = computeRegionSharpness(in: cgImage, pixelRect: centerRect)
        let tlScore = computeRegionSharpness(in: cgImage, pixelRect: topLeft)
        let trScore = computeRegionSharpness(in: cgImage, pixelRect: topRight)
        let blScore = computeRegionSharpness(in: cgImage, pixelRect: bottomLeft)
        let brScore = computeRegionSharpness(in: cgImage, pixelRect: bottomRight)
        let quadScores = [tlScore, trScore, blScore, brScore].sorted(by: >)

        let peakQuad = quadScores.first ?? centerScore
        // True radial shallow-DOF bokeh: compare center against the 2nd-sharpest outer corner (not the softest corner),
        // so empty blue sky in the top quadrants NEVER fakes shallow-DOF bokeh on wide landscapes!
        let secondSharpestQuad = quadScores.count >= 2 ? quadScores[1] : centerScore
        let radialBokeh = max(0.0, centerScore - secondSharpestQuad)
        let bottomSoftness = max(0.0, centerScore - max(blScore, brScore))
        let bokehContrast = min(radialBokeh, max(bottomSoftness + 6.0, radialBokeh * 0.75))

        let topTwoAvg = quadScores.count >= 2 ? (quadScores[0] + quadScores[1]) * 0.5 : peakQuad
        let scenicSharpness = min(100.0, max(0.0, centerScore * 0.45 + topTwoAvg * 0.55))

        // Quick downsampled luma histogram for highlight clipping, shadow crushing & mean luma
        let exposure = computeExposureClipRatios(in: cgImage)
        var exposurePenalty = 0.0
        if exposure.highlightClipRatio > 0.12 {
            exposurePenalty += min(22.0, (exposure.highlightClipRatio - 0.12) * 90.0)
        }
        if exposure.shadowCrushRatio > 0.20 {
            exposurePenalty += min(18.0, (exposure.shadowCrushRatio - 0.20) * 65.0)
        }

        let overall = min(100.0, max(0.0, scenicSharpness - exposurePenalty))
        return LandscapeQualityMetrics(
            scenicSharpnessScore: scenicSharpness,
            centerSharpnessScore: centerScore,
            peakZoneSharpnessScore: peakQuad,
            bokehContrast: bokehContrast,
            meanLuma: exposure.meanLuma,
            highlightClipRatio: exposure.highlightClipRatio,
            shadowCrushRatio: exposure.shadowCrushRatio,
            overallScore: overall
        )
    }

    private func computeExposureClipRatios(in cgImage: CGImage) -> (highlightClipRatio: Double, shadowCrushRatio: Double, meanLuma: Double) {
        let evalW = 96
        let evalH = 96
        var gray = [UInt8](repeating: 0, count: evalW * evalH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: evalW,
                      height: evalH,
                      bitsPerComponent: 8,
                      bytesPerRow: evalW,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: evalW, height: evalH))
            return true
        }
        guard ok else { return (0, 0, 128) }
        var highCount = 0
        var lowCount = 0
        var sum = 0
        for v in gray {
            sum += Int(v)
            if v >= 250 { highCount += 1 }
            if v <= 6 { lowCount += 1 }
        }
        let total = Double(gray.count)
        return (Double(highCount) / total, Double(lowCount) / total, Double(sum) / total)
    }

    // MARK: - Optical Sharpness (Laplacian Variance + Sobel Gradient)

    private func computeFaceSharpness(in cgImage: CGImage, face: VNFaceObservation) -> Double {
        let box = face.boundingBox
        let faceRect = pixelRect(forNormalizedVisionRect: box, imageWidth: cgImage.width, imageHeight: cgImage.height)
        let wholeFaceScore = computeRegionSharpness(in: cgImage, pixelRect: faceRect)

        var eyeScores: [Double] = []
        if let leftEye = face.landmarks?.leftEye, let rect = landmarkPixelRect(leftEye, inFaceBox: box, imageWidth: cgImage.width, imageHeight: cgImage.height) {
            eyeScores.append(computeRegionSharpness(in: cgImage, pixelRect: rect))
        }
        if let rightEye = face.landmarks?.rightEye, let rect = landmarkPixelRect(rightEye, inFaceBox: box, imageWidth: cgImage.width, imageHeight: cgImage.height) {
            eyeScores.append(computeRegionSharpness(in: cgImage, pixelRect: rect))
        }

        if !eyeScores.isEmpty {
            let bestEye = eyeScores.max() ?? wholeFaceScore
            let avgEye = eyeScores.reduce(0, +) / Double(eyeScores.count)
            let eyeComponent = bestEye * 0.65 + avgEye * 0.35
            return min(100.0, max(0.0, eyeComponent * 0.60 + wholeFaceScore * 0.40))
        }
        return wholeFaceScore
    }

    private func computeRegionSharpness(in cgImage: CGImage, pixelRect: CGRect) -> Double {
        let clamped = pixelRect.intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)).integral
        guard clamped.width >= 10, clamped.height >= 10,
              let cropped = cgImage.cropping(to: clamped) else {
            return 0
        }

        let srcW = cropped.width
        let srcH = cropped.height
        let maxEvalSide = 192
        let evalW: Int
        let evalH: Int
        if max(srcW, srcH) > maxEvalSide {
            let scale = Double(maxEvalSide) / Double(max(srcW, srcH))
            evalW = max(12, Int((Double(srcW) * scale).rounded()))
            evalH = max(12, Int((Double(srcH) * scale).rounded()))
        } else {
            evalW = srcW
            evalH = srcH
        }

        var gray = [UInt8](repeating: 0, count: evalW * evalH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: evalW,
                      height: evalH,
                      bitsPerComponent: 8,
                      bytesPerRow: evalW,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: evalW, height: evalH))
            return true
        }
        guard rendered else { return 0 }

        var lapSum = 0.0
        var lapSqSum = 0.0
        var gradSum = 0.0
        var lumaSum = 0.0
        var lumaSqSum = 0.0
        var count = 0

        for y in 1..<(evalH - 1) {
            let rowPrev = (y - 1) * evalW
            let rowCurr = y * evalW
            let rowNext = (y + 1) * evalW
            for x in 1..<(evalW - 1) {
                let c = Double(gray[rowCurr + x])
                let u = Double(gray[rowPrev + x])
                let d = Double(gray[rowNext + x])
                let l = Double(gray[rowCurr + x - 1])
                let r = Double(gray[rowCurr + x + 1])

                let lap = (u + d + l + r) - 4.0 * c
                lapSum += lap
                lapSqSum += lap * lap

                let gx = r - l
                let gy = d - u
                gradSum += sqrt(gx * gx + gy * gy)

                lumaSum += c
                lumaSqSum += c * c
                count += 1
            }
        }

        guard count > 0 else { return 0 }
        let n = Double(count)
        let lapMean = lapSum / n
        let lapVariance = max(0.0, lapSqSum / n - lapMean * lapMean)
        let meanGrad = gradSum / n
        let lumaMean = lumaSum / n
        let lumaStd = max(8.0, sqrt(max(0.0, lumaSqSum / n - lumaMean * lumaMean)))

        let normalizedLap = sqrt(lapVariance) / (lumaStd * 0.45 + 6.0)
        let normalizedGrad = meanGrad / (lumaStd * 0.70 + 8.0)

        let combinedMetric = normalizedLap * 0.62 + normalizedGrad * 0.38
        let score = 100.0 * (1.0 - exp(-2.15 * max(0.0, combinedMetric - 0.06)))
        return min(100.0, max(0.0, score))
    }

    // MARK: - Closed-Eye Detection (Eye Aspect Ratio)

    private func detectClosedEyes(face: VNFaceObservation) -> Bool {
        guard let landmarks = face.landmarks else { return false }
        let leftEAR = eyeAspectRatio(for: landmarks.leftEye)
        let rightEAR = eyeAspectRatio(for: landmarks.rightEye)

        switch (leftEAR, rightEAR) {
        case let (l?, r?):
            return (l < 0.16 && r < 0.16) || ((l + r) * 0.5 < 0.145)
        case let (l?, nil):
            return l < 0.14
        case let (nil, r?):
            return r < 0.14
        case (nil, nil):
            return false
        }
    }

    private func eyeAspectRatio(for region: VNFaceLandmarkRegion2D?) -> Double? {
        guard let region, region.pointCount >= 4 else { return nil }
        let pts = region.normalizedPoints
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in pts {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let width = Double(maxX - minX)
        let height = Double(maxY - minY)
        guard width > 0.01 else { return nil }
        return height / width
    }

    // MARK: - Leica-Style 1:1 Face Crop + Vision FeaturePrint Embedding

    private func makeFaceCropAndFeaturePrint(
        from cgImage: CGImage,
        normalizedBox: CGRect,
        maxSide: Int
    ) -> (jpegData: Data?, featurePrintData: Data?) {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let rawRect = pixelRect(forNormalizedVisionRect: normalizedBox, imageWidth: cgImage.width, imageHeight: cgImage.height)

        // 1. Tighter face crop for Vision FeaturePrint so background clothing doesn't dilute identity matching
        let tightSide = max(rawRect.width, rawRect.height) * 1.15
        let tightSquare = CGRect(
            x: rawRect.midX - tightSide * 0.5,
            y: rawRect.midY - tightSide * 0.5,
            width: tightSide,
            height: tightSide
        )
        .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        .integral

        var featureData: Data?
        if tightSquare.width >= 16, tightSquare.height >= 16,
           let tightCrop = cgImage.cropping(to: tightSquare) {
            let fpReq = VNGenerateImageFeaturePrintRequest()
            let fpHandler = VNImageRequestHandler(cgImage: tightCrop, orientation: .up, options: [:])
            if (try? fpHandler.perform([fpReq])) != nil,
               let obs = fpReq.results?.first {
                featureData = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
            }
        }

        // 2. Generous square crop with 28% breathing room for Leica-style 1:1 display
        let side = max(rawRect.width, rawRect.height) * 1.56
        let square = CGRect(
            x: rawRect.midX - side * 0.5,
            y: rawRect.midY - side * 0.5,
            width: side,
            height: side
        )
        .intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        .integral

        guard square.width >= 12, square.height >= 12,
              let cropped = cgImage.cropping(to: square) else {
            return (nil, featureData)
        }

        let targetSide = min(maxSide, max(cropped.width, cropped.height))
        let scale = CGFloat(targetSide) / CGFloat(max(cropped.width, cropped.height))
        let outW = max(16, Int((CGFloat(cropped.width) * scale).rounded()))
        let outH = max(16, Int((CGFloat(cropped.height) * scale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return (nil, featureData)
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let resized = ctx.makeImage() else { return (nil, featureData) }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return (nil, featureData)
        }
        CGImageDestinationAddImage(dest, resized, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return (nil, featureData) }
        return (data as Data, featureData)
    }

    // MARK: - Geometry Helpers

    private func pixelRect(forNormalizedVisionRect rect: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        let w = CGFloat(imageWidth)
        let h = CGFloat(imageHeight)
        let x = rect.minX * w
        let y = (1.0 - rect.maxY) * h
        return CGRect(x: x, y: y, width: rect.width * w, height: rect.height * h)
    }

    private func landmarkPixelRect(
        _ region: VNFaceLandmarkRegion2D,
        inFaceBox faceBox: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        guard region.pointCount >= 2 else { return nil }
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in region.normalizedPoints {
            let nx = faceBox.minX + p.x * faceBox.width
            let ny = faceBox.minY + p.y * faceBox.height
            if nx < minX { minX = nx }
            if nx > maxX { maxX = nx }
            if ny < minY { minY = ny }
            if ny > maxY { maxY = ny }
        }
        let raw = CGRect(x: minX, y: minY, width: max(0.001, maxX - minX), height: max(0.001, maxY - minY))
        let padded = raw.insetBy(dx: -raw.width * 0.45, dy: -raw.height * 0.85)
        return pixelRect(forNormalizedVisionRect: padded, imageWidth: imageWidth, imageHeight: imageHeight)
    }

    private func bestMatchingQuality(for box: CGRect, in observations: [VNFaceObservation]) -> Float? {
        var bestIoU: CGFloat = 0.25
        var bestQuality: Float?
        for obs in observations {
            let inter = box.intersection(obs.boundingBox)
            guard !inter.isNull else { continue }
            let interArea = inter.width * inter.height
            let unionArea = box.width * box.height + obs.boundingBox.width * obs.boundingBox.height - interArea
            guard unionArea > 0 else { continue }
            let iou = interArea / unionArea
            if iou > bestIoU, let q = obs.faceCaptureQuality {
                bestIoU = iou
                bestQuality = q
            }
        }
        return bestQuality
    }
}
