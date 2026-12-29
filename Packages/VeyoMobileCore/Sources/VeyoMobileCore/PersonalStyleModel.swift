import Foundation

/// Provenance of a locally stored personal style model.
public enum PersonalStyleOrigin: String, Codable, Equatable, Hashable, Sendable {
    /// Trained locally from the user's own editing samples.
    case personalTrained
    /// Bootstrapped as a reusable Base Model seed (anonymized numeric weights only).
    case baseModelBootstrap
    /// Imported via AirDrop or user-consented cloud drive weight pack.
    case importedWeightPack

    public var displayBadge: String {
        switch self {
        case .personalTrained: "本机自训练"
        case .baseModelBootstrap: "Base 种子"
        case .importedWeightPack: "已导入权重"
        }
    }
}

/// Scene- or time-conditioned residual grading offset learned from local samples.
public struct PersonalStyleContextOffset: Codable, Equatable, Hashable, Sendable {
    public var exposureDelta: Double
    public var contrastDelta: Double
    public var highlightsDelta: Double
    public var shadowsDelta: Double
    public var blacksDelta: Double
    public var temperatureDelta: Double
    public var saturationDelta: Double
    public var sampleCount: Int

    public init(
        exposureDelta: Double = 0,
        contrastDelta: Double = 0,
        highlightsDelta: Double = 0,
        shadowsDelta: Double = 0,
        blacksDelta: Double = 0,
        temperatureDelta: Double = 0,
        saturationDelta: Double = 0,
        sampleCount: Int = 0
    ) {
        self.exposureDelta = exposureDelta
        self.contrastDelta = contrastDelta
        self.highlightsDelta = highlightsDelta
        self.shadowsDelta = shadowsDelta
        self.blacksDelta = blacksDelta
        self.temperatureDelta = temperatureDelta
        self.saturationDelta = saturationDelta
        self.sampleCount = sampleCount
    }
}

/// Compact, interpretable on-device style + beauty/body preference model.
/// Designed to run in < 2ms on mobile CPU with zero background lag and ~3 KB footprint.
public struct PersonalStyleModel: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var subtitle: String
    public var origin: PersonalStyleOrigin
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public var sampleCount: Int
    public var aiAcceptedCount: Int
    public var aiSecondaryTweakCount: Int
    public var rawSampleCount: Int
    public var beautySampleCount: Int

    public var dominantSceneTags: [String]
    public var dominantMoodHint: String
    public var dominantTonalKey: String
    public var dominantTimeBucket: String

    /// Fraction of training samples where the user intentionally retained deep shadows (`0...1`).
    public var retainsShadowsRatio: Double
    /// Learned preference for pulling highlights back on high-headroom RAW files (`-1...1`).
    public var rawHighlightRecoveryBias: Double
    /// Learned preference for lifting shadows on high-headroom RAW files (`-1...1`).
    public var rawShadowRecoveryBias: Double

    /// Weighted base grade vector learned from all contributing samples.
    public var baseGrade: PersonalStyleGradeVector
    /// Average 16-bin luma histogram of input photos used to train this style.
    public var averageBeforeHistogram16: [Double]
    /// Scene-conditioned residual offsets keyed by scene tag (e.g. `"portrait"`, `"landscape"`).
    public var sceneOffsets: [String: PersonalStyleContextOffset]
    /// Capture-time residual offsets keyed by time bucket (e.g. `"goldenHour"`, `"night"`).
    public var timeBucketOffsets: [String: PersonalStyleContextOffset]
    /// Learned face beauty & body sculpting preference ratios.
    public var beautyBodyProfile: PhotoBeautyBodyDelta

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String = "",
        origin: PersonalStyleOrigin = .personalTrained,
        version: Int = 1,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        sampleCount: Int = 0,
        aiAcceptedCount: Int = 0,
        aiSecondaryTweakCount: Int = 0,
        rawSampleCount: Int = 0,
        beautySampleCount: Int = 0,
        dominantSceneTags: [String] = [],
        dominantMoodHint: String = "neutral",
        dominantTonalKey: String = "balanced",
        dominantTimeBucket: String = "daylight",
        retainsShadowsRatio: Double = 0.5,
        rawHighlightRecoveryBias: Double = 0,
        rawShadowRecoveryBias: Double = 0,
        baseGrade: PersonalStyleGradeVector = PersonalStyleGradeVector(),
        averageBeforeHistogram16: [Double] = Array(repeating: 1.0 / 16.0, count: 16),
        sceneOffsets: [String: PersonalStyleContextOffset] = [:],
        timeBucketOffsets: [String: PersonalStyleContextOffset] = [:],
        beautyBodyProfile: PhotoBeautyBodyDelta = PhotoBeautyBodyDelta()
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.origin = origin
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sampleCount = sampleCount
        self.aiAcceptedCount = aiAcceptedCount
        self.aiSecondaryTweakCount = aiSecondaryTweakCount
        self.rawSampleCount = rawSampleCount
        self.beautySampleCount = beautySampleCount
        self.dominantSceneTags = dominantSceneTags
        self.dominantMoodHint = dominantMoodHint
        self.dominantTonalKey = dominantTonalKey
        self.dominantTimeBucket = dominantTimeBucket
        self.retainsShadowsRatio = retainsShadowsRatio
        self.rawHighlightRecoveryBias = rawHighlightRecoveryBias
        self.rawShadowRecoveryBias = rawShadowRecoveryBias
        self.baseGrade = baseGrade
        self.averageBeforeHistogram16 = averageBeforeHistogram16
        self.sceneOffsets = sceneOffsets
        self.timeBucketOffsets = timeBucketOffsets
        self.beautyBodyProfile = beautyBodyProfile
    }

    public var hasBeautyBodyProfile: Bool {
        beautySampleCount > 0 && beautyBodyProfile.hasActivePreferences
    }
}

/// Multi-style branching decision returned before training overwrites or creates a model.
public enum StyleBranchAction: Equatable, Hashable, Sendable {
    case insufficientSamples(have: Int, required: Int)
    case createFirstModel(suggestedName: String, summary: String)
    case mergeIntoExisting(modelID: UUID, modelName: String, distance: Double, summary: String)
    case promptBranchOrMerge(
        closestModelID: UUID,
        closestModelName: String,
        distance: Double,
        suggestedNewName: String,
        reason: String
    )
}

/// Summary of pre-training inspection against existing models.
public struct PersonalStyleTrainingPlan: Equatable, Hashable, Sendable {
    public let totalSampleCount: Int
    public let candidateSampleCount: Int
    public let action: StyleBranchAction
    public let dominantSceneTags: [String]
    public let dominantMoodHint: String
    public let dominantTonalKey: String

    public init(
        totalSampleCount: Int,
        candidateSampleCount: Int,
        action: StyleBranchAction,
        dominantSceneTags: [String],
        dominantMoodHint: String,
        dominantTonalKey: String
    ) {
        self.totalSampleCount = totalSampleCount
        self.candidateSampleCount = candidateSampleCount
        self.action = action
        self.dominantSceneTags = dominantSceneTags
        self.dominantMoodHint = dominantMoodHint
        self.dominantTonalKey = dominantTonalKey
    }
}

/// Output of applying a `PersonalStyleModel` to a specific photo's tone and scene context.
public struct PersonalStyleInferenceResult: Equatable, Hashable, Sendable {
    public let modelID: UUID
    public let modelName: String
    public let confidence: Double
    public let matchedContextSummary: String
    public let predictedGrade: PersonalStyleGradeVector
    public let predictedBeautyBody: PhotoBeautyBodyDelta?

    public init(
        modelID: UUID,
        modelName: String,
        confidence: Double,
        matchedContextSummary: String,
        predictedGrade: PersonalStyleGradeVector,
        predictedBeautyBody: PhotoBeautyBodyDelta?
    ) {
        self.modelID = modelID
        self.modelName = modelName
        self.confidence = confidence
        self.matchedContextSummary = matchedContextSummary
        self.predictedGrade = predictedGrade
        self.predictedBeautyBody = predictedBeautyBody
    }
}

/// Result of deterministically merging local and remote personal style models across devices.
public struct PersonalStyleModelMergeResult: Equatable, Sendable {
    public let mergedModels: [PersonalStyleModel]
    public let addedCount: Int
    public let updatedCount: Int

    public init(mergedModels: [PersonalStyleModel], addedCount: Int, updatedCount: Int) {
        self.mergedModels = mergedModels
        self.addedCount = addedCount
        self.updatedCount = updatedCount
    }

    public var hasChanges: Bool { addedCount > 0 || updatedCount > 0 }
}

public extension PersonalStyleModel {
    /// Deterministic cross-device merge of personal style models (iOS <-> macOS <-> Windows).
    /// Unions all unique style branches by `id`; when both sides have the same `id`,
    /// the model with the newer `updatedAt` (> 0.5s delta), higher `version`, or larger `sampleCount` wins.
    static func mergePersonalModels(
        local: [PersonalStyleModel],
        incoming: [PersonalStyleModel]
    ) -> PersonalStyleModelMergeResult {
        var byID: [UUID: PersonalStyleModel] = [:]
        for model in local {
            byID[model.id] = model
        }
        var addedCount = 0
        var updatedCount = 0

        for remote in incoming {
            if let existing = byID[remote.id] {
                let timeDelta = remote.updatedAt.timeIntervalSince(existing.updatedAt)
                let remoteWins: Bool
                if abs(timeDelta) > 0.5 {
                    remoteWins = timeDelta > 0
                } else if remote.version != existing.version {
                    remoteWins = remote.version > existing.version
                } else if remote.sampleCount != existing.sampleCount {
                    remoteWins = remote.sampleCount > existing.sampleCount
                } else {
                    remoteWins = false
                }
                if remoteWins && remote != existing {
                    byID[remote.id] = remote
                    updatedCount += 1
                }
            } else {
                byID[remote.id] = remote
                addedCount += 1
            }
        }

        let sorted = byID.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return PersonalStyleModelMergeResult(
            mergedModels: sorted,
            addedCount: addedCount,
            updatedCount: updatedCount
        )
    }
}

/// Clean, anonymized weight pack (`.veyomodel.json`) for AirDrop handoff, personal cloud sync,
/// or bootstrapping a reusable Base Model without any photos, filenames, or personal metadata.
public struct PersonalStyleWeightPack: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 2
    public static let currentFeatureSchemaVersion = 1

    public let schemaVersion: Int
    public let exportedAt: Date
    public let isAnonymizedBaseModel: Bool
    public let sourcePlatform: String?
    public let featureSchemaVersion: Int?
    public let model: PersonalStyleModel

    public init(
        schemaVersion: Int = currentSchemaVersion,
        exportedAt: Date = Date(),
        isAnonymizedBaseModel: Bool,
        sourcePlatform: String? = nil,
        featureSchemaVersion: Int? = currentFeatureSchemaVersion,
        model: PersonalStyleModel
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.isAnonymizedBaseModel = isAnonymizedBaseModel
        self.sourcePlatform = sourcePlatform
        self.featureSchemaVersion = featureSchemaVersion
        self.model = model
    }
}

/// On-device trainer, multi-style divergence detector, and context-aware inference engine.
public enum PersonalStyleTrainer {
    /// Minimum local editing samples needed to train a reliable first model.
    public static let minimumSamplesToTrain: Int = 3
    /// Normalized distance threshold above which we prompt the user to branch a new style model.
    public static let styleBranchDivergenceThreshold: Double = 0.22

    // MARK: - 1. Pre-Training Multi-Style Branch Analysis

    public static func analyzeTrainingPlan(
        samples: [PersonalStyleSample],
        existingModels: [PersonalStyleModel]
    ) -> PersonalStyleTrainingPlan {
        guard samples.count >= minimumSamplesToTrain else {
            return PersonalStyleTrainingPlan(
                totalSampleCount: samples.count,
                candidateSampleCount: samples.count,
                action: .insufficientSamples(have: samples.count, required: minimumSamplesToTrain),
                dominantSceneTags: [],
                dominantMoodHint: "neutral",
                dominantTonalKey: "balanced"
            )
        }

        // Focus branching check on the most recent batch (up to 12 samples) so a new shoot
        // in a different style is clearly detected against older models.
        let sorted = samples.sorted { $0.capturedAt < $1.capturedAt }
        let recentBatch = Array(sorted.suffix(min(sorted.count, 12)))
        let candidateSummary = summarizeBatch(recentBatch)
        let suggestedName = suggestStyleName(
            sceneTags: candidateSummary.dominantScenes,
            moodHint: candidateSummary.dominantMood,
            tonalKey: candidateSummary.dominantKey
        )

        guard !existingModels.isEmpty else {
            return PersonalStyleTrainingPlan(
                totalSampleCount: samples.count,
                candidateSampleCount: recentBatch.count,
                action: .createFirstModel(
                    suggestedName: suggestedName,
                    summary: "将基于本机 \(samples.count) 条修图记录生成你的首个个人风格模型。"
                ),
                dominantSceneTags: candidateSummary.dominantScenes,
                dominantMoodHint: candidateSummary.dominantMood,
                dominantTonalKey: candidateSummary.dominantKey
            )
        }

        // Compare candidate batch against all existing models.
        var bestModel = existingModels[0]
        var bestDistance = Double.greatestFiniteMagnitude
        for model in existingModels {
            let d = styleDistance(batchSummary: candidateSummary, model: model)
            if d < bestDistance {
                bestDistance = d
                bestModel = model
            }
        }

        let moodChanged = candidateSummary.dominantMood != bestModel.dominantMoodHint
        let keyChanged = candidateSummary.dominantKey != bestModel.dominantTonalKey
        let sceneOverlap = !Set(candidateSummary.dominantScenes).isDisjoint(with: Set(bestModel.dominantSceneTags))

        if bestDistance >= styleBranchDivergenceThreshold || (moodChanged && keyChanged) {
            var reasons: [String] = []
            if bestDistance >= styleBranchDivergenceThreshold {
                reasons.append("调色参数差异明显（距离 \(String(format: "%.2f", bestDistance))）")
            }
            if moodChanged {
                reasons.append("情绪倾向变为「\(localizedMood(candidateSummary.dominantMood))」")
            }
            if keyChanged {
                reasons.append("影调变为「\(localizedKey(candidateSummary.dominantKey))」")
            }
            if !sceneOverlap, let firstScene = candidateSummary.dominantScenes.first {
                reasons.append("主要场景为「\(localizedScene(firstScene))」")
            }
            let reasonText = reasons.isEmpty
                ? "近期修图风格与现有模型差异较大，建议新建独立风格预设。"
                : "检测到近期修图与「\(bestModel.name)」差异较大：" + reasons.joined(separator: "、") + "。"

            return PersonalStyleTrainingPlan(
                totalSampleCount: samples.count,
                candidateSampleCount: recentBatch.count,
                action: .promptBranchOrMerge(
                    closestModelID: bestModel.id,
                    closestModelName: bestModel.name,
                    distance: bestDistance,
                    suggestedNewName: suggestedName,
                    reason: reasonText
                ),
                dominantSceneTags: candidateSummary.dominantScenes,
                dominantMoodHint: candidateSummary.dominantMood,
                dominantTonalKey: candidateSummary.dominantKey
            )
        }

        return PersonalStyleTrainingPlan(
            totalSampleCount: samples.count,
            candidateSampleCount: recentBatch.count,
            action: .mergeIntoExisting(
                modelID: bestModel.id,
                modelName: bestModel.name,
                distance: bestDistance,
                summary: "近期修图风格与「\(bestModel.name)」高度一致，可直接增量融合更新。"
            ),
            dominantSceneTags: candidateSummary.dominantScenes,
            dominantMoodHint: candidateSummary.dominantMood,
            dominantTonalKey: candidateSummary.dominantKey
        )
    }

    // MARK: - 2. On-Device Model Training & Incremental Refinement

    public static func trainNewModel(
        from samples: [PersonalStyleSample],
        name: String,
        origin: PersonalStyleOrigin = .personalTrained
    ) -> PersonalStyleModel {
        let sorted = samples.sorted { $0.capturedAt < $1.capturedAt }
        let weights = computeSampleWeights(for: sorted)
        let baseGrade = weightedAverageGrade(samples: sorted, weights: weights)
        let avgHist = weightedAverageHistogram(samples: sorted, weights: weights)
        let summary = summarizeBatch(sorted)
        let sceneOffsets = computeSceneOffsets(samples: sorted, weights: weights, baseGrade: baseGrade)
        let timeOffsets = computeTimeBucketOffsets(samples: sorted, weights: weights, baseGrade: baseGrade)
        let (beautyProfile, beautyCount) = computeBeautyBodyProfile(samples: sorted, weights: weights)
        let rawSamples = sorted.filter { $0.beforeTone.isRAWSource }
        let rawHighlightBias = rawSamples.isEmpty ? 0 : (rawSamples.map { $0.finalGrade.highlights / 100.0 }.reduce(0, +) / Double(rawSamples.count))
        let rawShadowBias = rawSamples.isEmpty ? 0 : (rawSamples.map { $0.finalGrade.shadows / 100.0 }.reduce(0, +) / Double(rawSamples.count))
        let retainsShadowsRatio = sorted.isEmpty ? 0.5 : (Double(sorted.filter { $0.contentContext.retainsShadows }.count) / Double(sorted.count))

        let subtitle = buildSubtitle(
            scenes: summary.dominantScenes,
            mood: summary.dominantMood,
            key: summary.dominantKey,
            hasBeauty: beautyCount > 0 && beautyProfile.hasActivePreferences
        )

        return PersonalStyleModel(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "我的个人风格" : name.trimmingCharacters(in: .whitespacesAndNewlines),
            subtitle: subtitle,
            origin: origin,
            version: 1,
            createdAt: Date(),
            updatedAt: Date(),
            sampleCount: sorted.count,
            aiAcceptedCount: sorted.filter { $0.feedbackKind == .aiAcceptedWithoutChanges }.count,
            aiSecondaryTweakCount: sorted.filter { $0.feedbackKind == .aiSecondaryTweak }.count,
            rawSampleCount: rawSamples.count,
            beautySampleCount: beautyCount,
            dominantSceneTags: summary.dominantScenes,
            dominantMoodHint: summary.dominantMood,
            dominantTonalKey: summary.dominantKey,
            dominantTimeBucket: summary.dominantTimeBucket,
            retainsShadowsRatio: retainsShadowsRatio,
            rawHighlightRecoveryBias: rawHighlightBias,
            rawShadowRecoveryBias: rawShadowBias,
            baseGrade: baseGrade,
            averageBeforeHistogram16: avgHist,
            sceneOffsets: sceneOffsets,
            timeBucketOffsets: timeOffsets,
            beautyBodyProfile: beautyProfile
        )
    }

    /// Incrementally updates an existing model with new samples, giving extra learning weight
    /// to secondary tweaks (`aiSecondaryTweak`) where the user corrected an AI recommendation.
    public static func mergeAndRefine(
        existing: PersonalStyleModel,
        with newSamples: [PersonalStyleSample]
    ) -> PersonalStyleModel {
        guard !newSamples.isEmpty else { return existing }
        let fresh = trainNewModel(from: newSamples, name: existing.name, origin: existing.origin)

        let tweakBonus = Double(fresh.aiSecondaryTweakCount) * 0.6
        let effectiveNewCount = Double(fresh.sampleCount) + tweakBonus
        let total = max(1.0, Double(existing.sampleCount) + effectiveNewCount)
        let alpha = min(0.65, max(0.20, effectiveNewCount / total))

        var updated = existing
        updated.version += 1
        updated.updatedAt = Date()
        updated.sampleCount += fresh.sampleCount
        updated.aiAcceptedCount += fresh.aiAcceptedCount
        updated.aiSecondaryTweakCount += fresh.aiSecondaryTweakCount
        updated.rawSampleCount += fresh.rawSampleCount
        updated.baseGrade = blendGradeVectors(existing.baseGrade, fresh.baseGrade, alpha: alpha)
        updated.averageBeforeHistogram16 = blendHistograms(existing.averageBeforeHistogram16, fresh.averageBeforeHistogram16, alpha: alpha)
        updated.retainsShadowsRatio = lerp(existing.retainsShadowsRatio, fresh.retainsShadowsRatio, alpha)
        updated.rawHighlightRecoveryBias = lerp(existing.rawHighlightRecoveryBias, fresh.rawHighlightRecoveryBias, alpha)
        updated.rawShadowRecoveryBias = lerp(existing.rawShadowRecoveryBias, fresh.rawShadowRecoveryBias, alpha)

        // Merge scene & time offsets
        for (scene, offset) in fresh.sceneOffsets {
            if let old = updated.sceneOffsets[scene] {
                updated.sceneOffsets[scene] = blendOffset(old, offset, alpha: alpha)
            } else {
                updated.sceneOffsets[scene] = offset
            }
        }
        for (bucket, offset) in fresh.timeBucketOffsets {
            if let old = updated.timeBucketOffsets[bucket] {
                updated.timeBucketOffsets[bucket] = blendOffset(old, offset, alpha: alpha)
            } else {
                updated.timeBucketOffsets[bucket] = offset
            }
        }

        // Merge beauty/body preferences when present
        if fresh.hasBeautyBodyProfile {
            if existing.hasBeautyBodyProfile {
                let beautyAlpha = min(0.6, Double(fresh.beautySampleCount) / Double(max(1, existing.beautySampleCount + fresh.beautySampleCount)))
                updated.beautyBodyProfile = blendBeautyBody(existing.beautyBodyProfile, fresh.beautyBodyProfile, alpha: beautyAlpha)
            } else {
                updated.beautyBodyProfile = fresh.beautyBodyProfile
            }
            updated.beautySampleCount += fresh.beautySampleCount
        }

        // Union top scene tags (up to 3)
        let mergedScenes = Array(NSOrderedSet(array: existing.dominantSceneTags + fresh.dominantSceneTags).compactMap { $0 as? String }.prefix(3))
        updated.dominantSceneTags = mergedScenes
        updated.subtitle = buildSubtitle(
            scenes: updated.dominantSceneTags,
            mood: updated.dominantMoodHint,
            key: updated.dominantTonalKey,
            hasBeauty: updated.hasBeautyBodyProfile
        )
        return updated
    }

    // MARK: - 3. Context-Aware Model Matching & Inference

    public static func matchBestModel(
        for beforeTone: PhotoToneStyleSummary,
        context: PhotoContentContext,
        among models: [PersonalStyleModel]
    ) -> (model: PersonalStyleModel, score: Double)? {
        guard !models.isEmpty else { return nil }
        var best: (PersonalStyleModel, Double)?
        for model in models {
            var score = 0.45
            let sceneMatches = Set(context.sceneTags).intersection(Set(model.dominantSceneTags)).count
            if sceneMatches > 0 {
                score += min(0.30, Double(sceneMatches) * 0.18)
            }
            if context.captureTimeBucket == model.dominantTimeBucket {
                score += 0.10
            }
            if beforeTone.tonalKeyTag == model.dominantTonalKey {
                score += 0.10
            }
            let histSim = histogramSimilarity(beforeTone.lumaHistogram16, model.averageBeforeHistogram16)
            score += histSim * 0.15
            let clamped = min(0.99, max(0.10, score))
            if best == nil || clamped > best!.1 {
                best = (model, clamped)
            }
        }
        return best
    }

    /// Predicts a tailored grade for a specific photo using the model's base style,
    /// scene/time offsets, RAW headroom, and highlight/shadow protection.
    public static func predictGrade(
        using model: PersonalStyleModel,
        for beforeTone: PhotoToneStyleSummary,
        context: PhotoContentContext,
        intensity: Double = 1.0
    ) -> PersonalStyleInferenceResult {
        let clampedIntensity = min(max(intensity, 0.0), 1.5)
        var grade = model.baseGrade
        var matchedNotes: [String] = []

        // 1. Apply matching scene offsets
        for tag in context.sceneTags {
            if let offset = model.sceneOffsets[tag], offset.sampleCount >= 1 {
                let w = min(1.0, Double(offset.sampleCount) / 3.0) * 0.65
                grade.exposure += offset.exposureDelta * w
                grade.contrast += offset.contrastDelta * w
                grade.highlights += offset.highlightsDelta * w
                grade.shadows += offset.shadowsDelta * w
                grade.blacks += offset.blacksDelta * w
                grade.temperature += offset.temperatureDelta * w
                grade.saturation += offset.saturationDelta * w
                matchedNotes.append(localizedScene(tag))
                break
            }
        }

        // 2. Apply capture time-of-day offset
        if let timeOffset = model.timeBucketOffsets[context.captureTimeBucket], timeOffset.sampleCount >= 1 {
            let w = min(1.0, Double(timeOffset.sampleCount) / 3.0) * 0.45
            grade.exposure += timeOffset.exposureDelta * w
            grade.temperature += timeOffset.temperatureDelta * w
            grade.shadows += timeOffset.shadowsDelta * w
            matchedNotes.append(localizedTimeBucket(context.captureTimeBucket))
        }

        // 3. RAW dynamic-range recovery adaptation (over/under-exposed scenes)
        if beforeTone.isRAWSource && beforeTone.estimatedRAWHeadroomEV >= 1.5 {
            if beforeTone.clipHigh > 0.025 {
                let extraPull = -min(35.0, beforeTone.clipHigh * 260.0) * (1.0 + max(0, -model.rawHighlightRecoveryBias))
                grade.highlights = max(-100.0, grade.highlights + extraPull)
                matchedNotes.append("RAW高光拉回")
            }
            if beforeTone.darkRatio > 0.42 && model.retainsShadowsRatio < 0.65 {
                let extraLift = min(30.0, (beforeTone.darkRatio - 0.35) * 90.0) * (1.0 + max(0, model.rawShadowRecoveryBias))
                grade.shadows = min(100.0, grade.shadows + extraLift)
                matchedNotes.append("RAW暗部宽容度补偿")
            }
        } else if beforeTone.clipHigh > 0.04 {
            // Non-RAW gentle highlight protection
            grade.highlights = max(-65.0, min(grade.highlights, -12.0))
        }

        // 4. Shadow-retention preference guard
        if model.retainsShadowsRatio >= 0.70 && grade.shadows > 8.0 {
            grade.shadows *= 0.45
        }

        // 5. Scale by user intensity
        grade = scaleGradeVector(grade, factor: clampedIntensity)

        let beautyOut: PhotoBeautyBodyDelta?
        if model.hasBeautyBodyProfile && (context.faceCount > 0 || context.sceneTags.contains("portrait")) {
            beautyOut = scaleBeautyBody(model.beautyBodyProfile, factor: min(1.0, clampedIntensity))
        } else {
            beautyOut = nil
        }

        let histSim = histogramSimilarity(beforeTone.lumaHistogram16, model.averageBeforeHistogram16)
        let confidence = min(0.98, max(0.35, 0.55 + histSim * 0.25 + min(0.18, Double(model.sampleCount) * 0.015)))
        let summary = matchedNotes.isEmpty ? "基础个人风格" : matchedNotes.joined(separator: " · ")

        return PersonalStyleInferenceResult(
            modelID: model.id,
            modelName: model.name,
            confidence: confidence,
            matchedContextSummary: summary,
            predictedGrade: grade,
            predictedBeautyBody: beautyOut
        )
    }

    /// Applies an inference result onto an existing `PhotoGradeSettings` non-destructively.
    public static func applyPrediction(
        _ prediction: PersonalStyleInferenceResult,
        to currentGrade: PhotoGradeSettings,
        applyBeautyBody: Bool
    ) -> PhotoGradeSettings {
        var next = currentGrade
        let v = prediction.predictedGrade
        next.exposure = clamp(v.exposure, -5.0, 5.0)
        next.contrast = clamp(v.contrast, -100, 100)
        next.highlights = clamp(v.highlights, -100, 100)
        next.shadows = clamp(v.shadows, -100, 100)
        next.whites = clamp(v.whites, -100, 100)
        next.blacks = clamp(v.blacks, -100, 100)
        next.temperature = clamp(v.temperature, -100, 100)
        next.tint = clamp(v.tint, -100, 100)
        next.texture = clamp(v.texture, -100, 100)
        next.clarity = clamp(v.clarity, -100, 100)
        next.dehaze = clamp(v.dehaze, -100, 100)
        next.vibrance = clamp(v.vibrance, -100, 100)
        next.saturation = clamp(v.saturation, -100, 100)
        next.bloom = clamp(v.bloom, 0, 100)
        next.grain = clamp(v.grain, 0, 100)
        next.isMonochrome = v.isMonochrome
        next.colorMixer.orange.hue = clamp(v.orangeHue, -100, 100)
        next.colorMixer.orange.saturation = clamp(v.orangeSaturation, -100, 100)
        next.colorMixer.orange.luminance = clamp(v.orangeLuminance, -100, 100)
        next.activePresetID = "personal-ai:\(prediction.modelID.uuidString)"
        next.presetIntensity = 1.0

        if applyBeautyBody, let beauty = prediction.predictedBeautyBody, beauty.hasActivePreferences {
            if !next.liquify.faceAdjustments.isEmpty {
                for idx in next.liquify.faceAdjustments.indices {
                    next.liquify.faceAdjustments[idx].slimFace = clamp(beauty.meanSlimFace, -1.0, 1.0)
                    next.liquify.faceAdjustments[idx].jawline = clamp(beauty.meanJawline, -1.0, 1.0)
                    next.liquify.faceAdjustments[idx].eyeEnlarge = clamp(beauty.meanEyeEnlarge, -1.0, 1.0)
                    next.liquify.faceAdjustments[idx].slimNose = clamp(beauty.meanSlimNose, -1.0, 1.0)
                    next.liquify.faceAdjustments[idx].smallFace = clamp(beauty.meanSmallFace, -1.0, 1.0)
                }
            }
            if !next.liquify.bodyAdjustments.isEmpty {
                for idx in next.liquify.bodyAdjustments.indices {
                    next.liquify.bodyAdjustments[idx].slimWaist = clamp(beauty.meanSlimWaist, -1.0, 1.0)
                    next.liquify.bodyAdjustments[idx].slimLegs = clamp(beauty.meanSlimLegs, -1.0, 1.0)
                    next.liquify.bodyAdjustments[idx].elongateLegs = clamp(beauty.meanElongateLegs, -1.0, 1.0)
                    next.liquify.bodyAdjustments[idx].smallHead = clamp(beauty.meanSmallHead, -1.0, 1.0)
                }
            }
        }
        return next
    }

    // MARK: - Internal Helpers

    private struct BatchSummary {
        let averageGrade: PersonalStyleGradeVector
        let dominantScenes: [String]
        let dominantMood: String
        let dominantKey: String
        let dominantTimeBucket: String
    }

    private static func computeSampleWeights(for sortedSamples: [PersonalStyleSample]) -> [Double] {
        let count = sortedSamples.count
        guard count > 0 else { return [] }
        return sortedSamples.enumerated().map { idx, sample in
            // Recency factor: older samples decay gently down to 0.55, newest is 1.0.
            let recency = 0.55 + 0.45 * (Double(idx + 1) / Double(count))
            let feedbackWeight: Double
            switch sample.feedbackKind {
            case .manualEdit: feedbackWeight = 1.0
            case .aiAcceptedWithoutChanges: feedbackWeight = 1.3
            case .aiSecondaryTweak: feedbackWeight = 1.6
            }
            return recency * feedbackWeight
        }
    }

    private static func weightedAverageGrade(samples: [PersonalStyleSample], weights: [Double]) -> PersonalStyleGradeVector {
        guard !samples.isEmpty else { return PersonalStyleGradeVector() }
        let totalW = max(1e-6, weights.reduce(0, +))
        var out = PersonalStyleGradeVector()
        var monoWeight = 0.0
        for (sample, w) in zip(samples, weights) {
            let g = sample.finalGrade
            out.exposure += g.exposure * w
            out.contrast += g.contrast * w
            out.highlights += g.highlights * w
            out.shadows += g.shadows * w
            out.whites += g.whites * w
            out.blacks += g.blacks * w
            out.temperature += g.temperature * w
            out.tint += g.tint * w
            out.texture += g.texture * w
            out.clarity += g.clarity * w
            out.dehaze += g.dehaze * w
            out.vibrance += g.vibrance * w
            out.saturation += g.saturation * w
            out.bloom += g.bloom * w
            out.grain += g.grain * w
            out.orangeHue += g.orangeHue * w
            out.orangeSaturation += g.orangeSaturation * w
            out.orangeLuminance += g.orangeLuminance * w
            if g.isMonochrome { monoWeight += w }
        }
        out.exposure /= totalW
        out.contrast /= totalW
        out.highlights /= totalW
        out.shadows /= totalW
        out.whites /= totalW
        out.blacks /= totalW
        out.temperature /= totalW
        out.tint /= totalW
        out.texture /= totalW
        out.clarity /= totalW
        out.dehaze /= totalW
        out.vibrance /= totalW
        out.saturation /= totalW
        out.bloom /= totalW
        out.grain /= totalW
        out.orangeHue /= totalW
        out.orangeSaturation /= totalW
        out.orangeLuminance /= totalW
        out.isMonochrome = (monoWeight / totalW) >= 0.5
        return out
    }

    private static func weightedAverageHistogram(samples: [PersonalStyleSample], weights: [Double]) -> [Double] {
        var bins = Array(repeating: 0.0, count: 16)
        let totalW = max(1e-6, weights.reduce(0, +))
        for (sample, w) in zip(samples, weights) where sample.beforeTone.lumaHistogram16.count == 16 {
            for i in 0..<16 {
                bins[i] += sample.beforeTone.lumaHistogram16[i] * w
            }
        }
        return bins.map { $0 / totalW }
    }

    private static func computeSceneOffsets(
        samples: [PersonalStyleSample],
        weights: [Double],
        baseGrade: PersonalStyleGradeVector
    ) -> [String: PersonalStyleContextOffset] {
        var buckets: [String: [(PersonalStyleSample, Double)]] = [:]
        for (sample, w) in zip(samples, weights) {
            for tag in sample.contentContext.sceneTags {
                buckets[tag, default: []].append((sample, w))
            }
        }
        var result: [String: PersonalStyleContextOffset] = [:]
        for (tag, pairs) in buckets where pairs.count >= 2 {
            result[tag] = computeOffset(pairs: pairs, baseGrade: baseGrade)
        }
        return result
    }

    private static func computeTimeBucketOffsets(
        samples: [PersonalStyleSample],
        weights: [Double],
        baseGrade: PersonalStyleGradeVector
    ) -> [String: PersonalStyleContextOffset] {
        var buckets: [String: [(PersonalStyleSample, Double)]] = [:]
        for (sample, w) in zip(samples, weights) {
            buckets[sample.contentContext.captureTimeBucket, default: []].append((sample, w))
        }
        var result: [String: PersonalStyleContextOffset] = [:]
        for (bucket, pairs) in buckets where pairs.count >= 2 {
            result[bucket] = computeOffset(pairs: pairs, baseGrade: baseGrade)
        }
        return result
    }

    private static func computeOffset(
        pairs: [(PersonalStyleSample, Double)],
        baseGrade: PersonalStyleGradeVector
    ) -> PersonalStyleContextOffset {
        let totalW = max(1e-6, pairs.map(\.1).reduce(0, +))
        // Ridge shrinkage keeps small-sample offsets conservative and stable.
        let shrinkage = Double(pairs.count) / (Double(pairs.count) + 2.0)
        var dExp = 0.0, dCon = 0.0, dHi = 0.0, dSh = 0.0, dBl = 0.0, dTemp = 0.0, dSat = 0.0
        for (sample, w) in pairs {
            let g = sample.finalGrade
            dExp += (g.exposure - baseGrade.exposure) * w
            dCon += (g.contrast - baseGrade.contrast) * w
            dHi += (g.highlights - baseGrade.highlights) * w
            dSh += (g.shadows - baseGrade.shadows) * w
            dBl += (g.blacks - baseGrade.blacks) * w
            dTemp += (g.temperature - baseGrade.temperature) * w
            dSat += (g.saturation - baseGrade.saturation) * w
        }
        return PersonalStyleContextOffset(
            exposureDelta: (dExp / totalW) * shrinkage,
            contrastDelta: (dCon / totalW) * shrinkage,
            highlightsDelta: (dHi / totalW) * shrinkage,
            shadowsDelta: (dSh / totalW) * shrinkage,
            blacksDelta: (dBl / totalW) * shrinkage,
            temperatureDelta: (dTemp / totalW) * shrinkage,
            saturationDelta: (dSat / totalW) * shrinkage,
            sampleCount: pairs.count
        )
    }

    private static func computeBeautyBodyProfile(
        samples: [PersonalStyleSample],
        weights: [Double]
    ) -> (PhotoBeautyBodyDelta, Int) {
        let active = zip(samples, weights).filter { $0.0.beautyBodyPreference.hasActivePreferences }
        guard !active.isEmpty else { return (PhotoBeautyBodyDelta(), 0) }
        let totalW = max(1e-6, active.map(\.1).reduce(0, +))
        var out = PhotoBeautyBodyDelta()
        for (sample, w) in active {
            let b = sample.beautyBodyPreference
            out.meanSlimFace += b.meanSlimFace * w
            out.meanJawline += b.meanJawline * w
            out.meanEyeEnlarge += b.meanEyeEnlarge * w
            out.meanSlimNose += b.meanSlimNose * w
            out.meanSmallFace += b.meanSmallFace * w
            out.meanSlimWaist += b.meanSlimWaist * w
            out.meanSlimLegs += b.meanSlimLegs * w
            out.meanElongateLegs += b.meanElongateLegs * w
            out.meanSmallHead += b.meanSmallHead * w
            out.skinSmoothingProxy += b.skinSmoothingProxy * w
        }
        out.meanSlimFace /= totalW
        out.meanJawline /= totalW
        out.meanEyeEnlarge /= totalW
        out.meanSlimNose /= totalW
        out.meanSmallFace /= totalW
        out.meanSlimWaist /= totalW
        out.meanSlimLegs /= totalW
        out.meanElongateLegs /= totalW
        out.meanSmallHead /= totalW
        out.skinSmoothingProxy /= totalW
        return (out, active.count)
    }

    private static func summarizeBatch(_ samples: [PersonalStyleSample]) -> BatchSummary {
        let weights = computeSampleWeights(for: samples)
        let avgGrade = weightedAverageGrade(samples: samples, weights: weights)

        var sceneCounts: [String: Int] = [:]
        var moodCounts: [String: Int] = [:]
        var keyCounts: [String: Int] = [:]
        var timeCounts: [String: Int] = [:]
        for s in samples {
            for tag in s.contentContext.sceneTags {
                sceneCounts[tag, default: 0] += 1
            }
            moodCounts[s.contentContext.moodHint, default: 0] += 1
            let keyTag = s.afterTone?.tonalKeyTag ?? s.beforeTone.tonalKeyTag
            keyCounts[keyTag, default: 0] += 1
            timeCounts[s.contentContext.captureTimeBucket, default: 0] += 1
        }
        let dominantScenes = sceneCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        let dominantMood = moodCounts.max { $0.value < $1.value }?.key ?? "neutral"
        let dominantKey = keyCounts.max { $0.value < $1.value }?.key ?? "balanced"
        let dominantTime = timeCounts.max { $0.value < $1.value }?.key ?? "daylight"

        return BatchSummary(
            averageGrade: avgGrade,
            dominantScenes: dominantScenes,
            dominantMood: dominantMood,
            dominantKey: dominantKey,
            dominantTimeBucket: dominantTime
        )
    }

    private static func styleDistance(batchSummary: BatchSummary, model: PersonalStyleModel) -> Double {
        var dist = batchSummary.averageGrade.normalizedDistance(to: model.baseGrade)
        if batchSummary.dominantMood != model.dominantMoodHint { dist += 0.08 }
        if batchSummary.dominantKey != model.dominantTonalKey { dist += 0.08 }
        if batchSummary.averageGrade.isMonochrome != model.baseGrade.isMonochrome { dist += 0.25 }
        return dist
    }

    private static func histogramSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0.5 }
        // Histogram intersection in [0, 1]
        var sum = 0.0
        for i in 0..<a.count {
            sum += min(max(0, a[i]), max(0, b[i]))
        }
        return clamp(sum, 0, 1)
    }

    private static func blendGradeVectors(_ a: PersonalStyleGradeVector, _ b: PersonalStyleGradeVector, alpha: Double) -> PersonalStyleGradeVector {
        var out = PersonalStyleGradeVector()
        out.exposure = lerp(a.exposure, b.exposure, alpha)
        out.contrast = lerp(a.contrast, b.contrast, alpha)
        out.highlights = lerp(a.highlights, b.highlights, alpha)
        out.shadows = lerp(a.shadows, b.shadows, alpha)
        out.whites = lerp(a.whites, b.whites, alpha)
        out.blacks = lerp(a.blacks, b.blacks, alpha)
        out.temperature = lerp(a.temperature, b.temperature, alpha)
        out.tint = lerp(a.tint, b.tint, alpha)
        out.texture = lerp(a.texture, b.texture, alpha)
        out.clarity = lerp(a.clarity, b.clarity, alpha)
        out.dehaze = lerp(a.dehaze, b.dehaze, alpha)
        out.vibrance = lerp(a.vibrance, b.vibrance, alpha)
        out.saturation = lerp(a.saturation, b.saturation, alpha)
        out.bloom = lerp(a.bloom, b.bloom, alpha)
        out.grain = lerp(a.grain, b.grain, alpha)
        out.orangeHue = lerp(a.orangeHue, b.orangeHue, alpha)
        out.orangeSaturation = lerp(a.orangeSaturation, b.orangeSaturation, alpha)
        out.orangeLuminance = lerp(a.orangeLuminance, b.orangeLuminance, alpha)
        out.isMonochrome = alpha >= 0.5 ? b.isMonochrome : a.isMonochrome
        return out
    }

    private static func scaleGradeVector(_ v: PersonalStyleGradeVector, factor: Double) -> PersonalStyleGradeVector {
        var out = v
        out.exposure *= factor
        out.contrast *= factor
        out.highlights *= factor
        out.shadows *= factor
        out.whites *= factor
        out.blacks *= factor
        out.temperature *= factor
        out.tint *= factor
        out.texture *= factor
        out.clarity *= factor
        out.dehaze *= factor
        out.vibrance *= factor
        out.saturation *= factor
        out.bloom *= factor
        out.grain *= factor
        out.orangeHue *= factor
        out.orangeSaturation *= factor
        out.orangeLuminance *= factor
        return out
    }

    private static func blendHistograms(_ a: [Double], _ b: [Double], alpha: Double) -> [Double] {
        guard a.count == 16, b.count == 16 else { return b.count == 16 ? b : a }
        return zip(a, b).map { lerp($0, $1, alpha) }
    }

    private static func blendOffset(_ a: PersonalStyleContextOffset, _ b: PersonalStyleContextOffset, alpha: Double) -> PersonalStyleContextOffset {
        PersonalStyleContextOffset(
            exposureDelta: lerp(a.exposureDelta, b.exposureDelta, alpha),
            contrastDelta: lerp(a.contrastDelta, b.contrastDelta, alpha),
            highlightsDelta: lerp(a.highlightsDelta, b.highlightsDelta, alpha),
            shadowsDelta: lerp(a.shadowsDelta, b.shadowsDelta, alpha),
            blacksDelta: lerp(a.blacksDelta, b.blacksDelta, alpha),
            temperatureDelta: lerp(a.temperatureDelta, b.temperatureDelta, alpha),
            saturationDelta: lerp(a.saturationDelta, b.saturationDelta, alpha),
            sampleCount: a.sampleCount + b.sampleCount
        )
    }

    private static func blendBeautyBody(_ a: PhotoBeautyBodyDelta, _ b: PhotoBeautyBodyDelta, alpha: Double) -> PhotoBeautyBodyDelta {
        PhotoBeautyBodyDelta(
            meanSlimFace: lerp(a.meanSlimFace, b.meanSlimFace, alpha),
            meanJawline: lerp(a.meanJawline, b.meanJawline, alpha),
            meanEyeEnlarge: lerp(a.meanEyeEnlarge, b.meanEyeEnlarge, alpha),
            meanSlimNose: lerp(a.meanSlimNose, b.meanSlimNose, alpha),
            meanSmallFace: lerp(a.meanSmallFace, b.meanSmallFace, alpha),
            meanSlimWaist: lerp(a.meanSlimWaist, b.meanSlimWaist, alpha),
            meanSlimLegs: lerp(a.meanSlimLegs, b.meanSlimLegs, alpha),
            meanElongateLegs: lerp(a.meanElongateLegs, b.meanElongateLegs, alpha),
            meanSmallHead: lerp(a.meanSmallHead, b.meanSmallHead, alpha),
            manualLiquifyStrokeCount: max(a.manualLiquifyStrokeCount, b.manualLiquifyStrokeCount),
            skinSmoothingProxy: lerp(a.skinSmoothingProxy, b.skinSmoothingProxy, alpha)
        )
    }

    private static func scaleBeautyBody(_ b: PhotoBeautyBodyDelta, factor: Double) -> PhotoBeautyBodyDelta {
        PhotoBeautyBodyDelta(
            meanSlimFace: b.meanSlimFace * factor,
            meanJawline: b.meanJawline * factor,
            meanEyeEnlarge: b.meanEyeEnlarge * factor,
            meanSlimNose: b.meanSlimNose * factor,
            meanSmallFace: b.meanSmallFace * factor,
            meanSlimWaist: b.meanSlimWaist * factor,
            meanSlimLegs: b.meanSlimLegs * factor,
            meanElongateLegs: b.meanElongateLegs * factor,
            meanSmallHead: b.meanSmallHead * factor,
            manualLiquifyStrokeCount: b.manualLiquifyStrokeCount,
            skinSmoothingProxy: b.skinSmoothingProxy * factor
        )
    }

    private static func suggestStyleName(sceneTags: [String], moodHint: String, tonalKey: String) -> String {
        if sceneTags.contains("sweetPortrait") { return "清新糖水人像" }
        if moodHint == "monochrome" { return "黑白纪实风" }
        if moodHint == "moody" || tonalKey == "lowKey" {
            return sceneTags.contains("portrait") ? "暗调情绪人像" : "暗调质感风"
        }
        if moodHint == "airy" || tonalKey == "highKey" {
            return sceneTags.contains("portrait") ? "通透明亮人像" : "清透空气感"
        }
        if sceneTags.contains("landscape") || sceneTags.contains("sky") {
            return moodHint == "warm" ? "暖金风光" : "通透风光"
        }
        if sceneTags.contains("portrait") { return "专属人像调色" }
        return moodHint == "warm" ? "暖调日常风" : "我的个人风格"
    }

    private static func buildSubtitle(scenes: [String], mood: String, key: String, hasBeauty: Bool) -> String {
        var parts: [String] = []
        if let first = scenes.first { parts.append(localizedScene(first)) }
        parts.append(localizedKey(key))
        parts.append(localizedMood(mood))
        if hasBeauty { parts.append("含美颜瘦身偏好") }
        return parts.joined(separator: " · ")
    }

    private static func localizedScene(_ tag: String) -> String {
        switch tag {
        case "sweetPortrait": "糖水人像"
        case "portrait": "人像"
        case "group": "团体"
        case "landscape": "风光"
        case "sky": "天空"
        default: "通用"
        }
    }

    private static func localizedMood(_ mood: String) -> String {
        switch mood {
        case "moody": "情绪暗调"
        case "airy": "清透空气"
        case "warm": "温暖"
        case "monochrome": "黑白"
        default: "自然"
        }
    }

    private static func localizedKey(_ key: String) -> String {
        switch key {
        case "lowKey": "低调"
        case "highKey": "高调"
        default: "均衡"
        }
    }

    private static func localizedTimeBucket(_ bucket: String) -> String {
        switch bucket {
        case "dawn": "清晨"
        case "daylight": "日间"
        case "goldenHour": "黄金时刻"
        case "blueHour": "蓝调时刻"
        case "night": "夜景"
        default: "通用时段"
        }
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v))
    }
}

/// Local-only persistence & `.veyomodel.json` weight-pack export/import store.
/// Excluded from iCloud/iTunes backup by default.
public final class PersonalStyleModelStore: @unchecked Sendable {
    public let fileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let baseDir: URL
        if let directoryURL {
            baseDir = directoryURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            baseDir = appSupport.appendingPathComponent("VeyoPersonalAI", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent("personal_models.json", isDirectory: false)
    }

    public func loadAll() -> [PersonalStyleModel] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PersonalStyleModel].self, from: data)) ?? []
    }

    public func saveAll(_ models: [PersonalStyleModel]) throws {
        lock.lock()
        defer { lock.unlock() }
        let dir = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(models)
        try data.write(to: fileURL, options: [.atomic])
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = fileURL
        try? mutableURL.setResourceValues(resourceValues)
    }

    public func upsert(_ model: PersonalStyleModel) throws -> [PersonalStyleModel] {
        var all = loadAll()
        if let idx = all.firstIndex(where: { $0.id == model.id }) {
            all[idx] = model
        } else {
            all.insert(model, at: 0)
        }
        try saveAll(all)
        return all
    }

    public func delete(id: UUID) throws -> [PersonalStyleModel] {
        var all = loadAll()
        all.removeAll { $0.id == id }
        try saveAll(all)
        return all
    }

    @discardableResult
    public func mergeAndSave(remote: [PersonalStyleModel]) throws -> PersonalStyleModelMergeResult {
        let local = loadAll()
        let result = PersonalStyleModel.mergePersonalModels(local: local, incoming: remote)
        if result.hasChanges {
            try saveAll(result.mergedModels)
        }
        return result
    }

    /// Exports a standalone `.veyomodel.json` weight pack into a temporary file suitable for AirDrop
    /// or user-initiated cloud drive upload. Contains zero photos, filenames, or personal metadata.
    public func exportWeightPackURL(for model: PersonalStyleModel, asBaseModel: Bool) throws -> URL {
        var exportedModel = model
        if asBaseModel {
            exportedModel.id = UUID()
            exportedModel.origin = .baseModelBootstrap
        }
        let pack = PersonalStyleWeightPack(
            isAnonymizedBaseModel: asBaseModel,
            sourcePlatform: "iOS",
            featureSchemaVersion: PersonalStyleWeightPack.currentFeatureSchemaVersion,
            model: exportedModel
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(pack)

        let safeName = exportedModel.name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let suffix = asBaseModel ? "_BaseModel" : "_PersonalWeights"
        let outURL = fileManager.temporaryDirectory
            .appendingPathComponent("\(safeName)\(suffix).veyomodel.json", isDirectory: false)
        try data.write(to: outURL, options: [.atomic])
        return outURL
    }

    public func importWeightPack(from url: URL) throws -> PersonalStyleModel {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pack = try decoder.decode(PersonalStyleWeightPack.self, from: data)
        var imported = pack.model
        imported.origin = pack.isAnonymizedBaseModel ? .baseModelBootstrap : .importedWeightPack
        imported.updatedAt = Date()
        _ = try upsert(imported)
        return imported
    }
}
