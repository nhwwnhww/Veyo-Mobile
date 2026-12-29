import CoreGraphics
import Foundation
import Observation
import QuartzCore
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

/// `@MainActor` coordinator for P1 AI Privacy Policy (`local_policy.json`),
/// real-time Compute / Battery / Thermal / Lag Protection (`ComputeBudgetGuard`),
/// and local-only Personal Style Sample Collection (`style_samples.jsonl`).
@MainActor
@Observable
public final class PersonalAIGovernanceManager {
    public private(set) var policy: LocalPrivacyPolicy
    public private(set) var budgetSnapshot: ComputeBudgetSnapshot
    public private(set) var datasetStats: PersonalStyleDatasetStats
    public private(set) var personalModels: [PersonalStyleModel] = []
    public private(set) var isTrainingPersonalModel: Bool = false
    public var pendingTrainingPlan: PersonalStyleTrainingPlan?
    public var lastTrainingNotice: String?
    public var activeLagWarningBanner: String?
    public var statusToast: String?

    // MARK: - P5 Cloud Tiered Model Hub & Camera Adapter Packs
    public private(set) var modelCatalog: [CloudAIModelDescriptor] = CloudModelHubDefaults.starterModels
    public private(set) var installedModels: [InstalledAIModelRecord] = []
    public private(set) var latestBenchmarkByModelID: [String: AIModelBenchmarkResult] = [:]
    public private(set) var modelCatalogSourceLabel: String = "内置离线初始清单"
    public private(set) var isRefreshingModelCatalog: Bool = false
    public private(set) var installingModelID: String? = nil
    public private(set) var benchmarkingModelID: String? = nil
    public var modelHubNotice: String? = nil

    public private(set) var cameraAdapterCatalog: [CameraAdapterPackDescriptor] = CloudModelHubDefaults.starterCameraAdapters
    public private(set) var installedCameraAdapters: [InstalledCameraAdapterRecord] = []
    public private(set) var cameraAdapterSourceLabel: String = "内置离线初始清单"
    public private(set) var isRefreshingAdapterCatalog: Bool = false
    public private(set) var installingAdapterID: String? = nil
    public var cameraAdapterNotice: String? = nil

    @ObservationIgnored private let policyStore: LocalPrivacyPolicyStore
    @ObservationIgnored private let sampleStore: PersonalStyleSampleStore
    @ObservationIgnored private let modelStore: PersonalStyleModelStore
    @ObservationIgnored private let cloudModelStore: CloudModelHubStore
    @ObservationIgnored private let cameraAdapterStore: CameraAdapterPackStore
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var isUnderMemoryPressure: Bool = false
    @ObservationIgnored private var isInteractiveBusy: Bool = false
    @ObservationIgnored private var measuredFPS: Double?
    @ObservationIgnored private var sustainedLagSeconds: Double = 0
    @ObservationIgnored nonisolated(unsafe) private var fpsDisplayLink: CADisplayLink?
    @ObservationIgnored nonisolated(unsafe) private var fpsDisplayLinkTarget: FPSDisplayLinkTarget?
    @ObservationIgnored private var lastDisplayLinkTimestamp: CFTimeInterval = 0
    @ObservationIgnored private var smoothedFrameDuration: Double = 1.0 / 60.0
    @ObservationIgnored private var memoryPressureResetTask: Task<Void, Never>?

    /// Tracks the AI-recommended baseline grade per clip so we can distinguish
    /// "accepted without edits" (positive) vs. "secondary tweak" (residual delta).
    @ObservationIgnored private var aiRecommendedGradeByClipID: [UUID: PersonalStyleGradeVector] = [:]
    /// Deduplication signature so repeated saves of the exact same edit don't spam JSONL.
    @ObservationIgnored private var lastLoggedSignatureByClipID: [UUID: String] = [:]

    public init(
        policyStore: LocalPrivacyPolicyStore = LocalPrivacyPolicyStore(),
        sampleStore: PersonalStyleSampleStore = PersonalStyleSampleStore(),
        modelStore: PersonalStyleModelStore = PersonalStyleModelStore(),
        cloudModelStore: CloudModelHubStore = CloudModelHubStore(),
        cameraAdapterStore: CameraAdapterPackStore = CameraAdapterPackStore()
    ) {
        self.policyStore = policyStore
        self.sampleStore = sampleStore
        self.modelStore = modelStore
        self.cloudModelStore = cloudModelStore
        self.cameraAdapterStore = cameraAdapterStore
        let loadedPolicy = policyStore.load()
        self.policy = loadedPolicy
        self.datasetStats = sampleStore.computeStats()
        self.personalModels = modelStore.loadAll()
        let loadedHubModels = cloudModelStore.loadInstalled()
        self.installedModels = loadedHubModels
        var initialBenchmarks: [String: AIModelBenchmarkResult] = [:]
        for rec in loadedHubModels {
            if let b = rec.lastBenchmark {
                initialBenchmarks[rec.id] = b
            }
        }
        self.latestBenchmarkByModelID = initialBenchmarks
        self.installedCameraAdapters = cameraAdapterStore.loadInstalled()
        self.budgetSnapshot = ComputeBudgetEvaluator.evaluate(
            telemetry: Self.readLiveTelemetry(
                isUnderMemoryPressure: false,
                isInteractiveBusy: false,
                measuredFPS: nil,
                sustainedLagSeconds: 0
            ),
            settings: loadedPolicy.computeProtection
        )

        UIDevice.current.isBatteryMonitoringEnabled = true
        installSystemObservers()
        refreshBudgetSnapshot()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        fpsDisplayLink?.invalidate()
    }

    // MARK: - Policy & Consent Mutations

    public var policyFileURL: URL { policyStore.fileURL }

    public func isGranted(_ scope: PrivacyConsentScope) -> Bool {
        policy.isGranted(scope)
    }

    public func setConsent(_ granted: Bool, for scope: PrivacyConsentScope) {
        policy.setConsent(granted, for: scope)
        persistPolicy()
        if !granted && scope == .localStyleTraining {
            stopFPSProbe()
            activeLagWarningBanner = nil
        }
        refreshBudgetSnapshot()
    }

    public func updateComputeProtection(_ mutate: (inout AIComputeProtectionSettings) -> Void) {
        mutate(&policy.computeProtection)
        persistPolicy()
        refreshBudgetSnapshot()
    }

    public func updateCloudEndpoints(_ endpoints: LocalCloudEndpointConfig) {
        policy.cloudEndpoints = endpoints
        persistPolicy()
    }

    public func prepareAirDropPolicyURL() -> URL? {
        try? policyStore.prepareTemporaryAirDropExportURL()
    }

    public func resetPolicyToDefaults() {
        if let fresh = try? policyStore.resetPolicy() {
            policy = fresh
            stopFPSProbe()
            activeLagWarningBanner = nil
            refreshBudgetSnapshot()
        }
    }

    public func clearAllLocalSamples() {
        try? sampleStore.clearAll()
        lastLoggedSignatureByClipID.removeAll()
        aiRecommendedGradeByClipID.removeAll()
        datasetStats = sampleStore.computeStats()
    }

    public func refreshDatasetStats() {
        datasetStats = sampleStore.computeStats()
    }

    private func persistPolicy() {
        _ = try? policyStore.save(policy)
    }

    // MARK: - Compute Budget & FPS Lag Probe

    public func setInteractiveBusy(_ busy: Bool) {
        guard isInteractiveBusy != busy else { return }
        isInteractiveBusy = busy
        refreshBudgetSnapshot()
    }

    /// Starts or stops the lightweight `CADisplayLink` lag probe.
    /// Only runs when local AI training is enabled AND the user is actively editing.
    public func setDevelopMonitoringActive(_ active: Bool) {
        if active && policy.isGranted(.localStyleTraining) && policy.computeProtection.autoDisableOnSevereLag {
            startFPSProbe()
        } else {
            stopFPSProbe()
        }
    }

    public func dismissLagWarningBanner() {
        activeLagWarningBanner = nil
    }

    public func refreshBudgetSnapshot() {
        let telemetry = Self.readLiveTelemetry(
            isUnderMemoryPressure: isUnderMemoryPressure,
            isInteractiveBusy: isInteractiveBusy,
            measuredFPS: measuredFPS,
            sustainedLagSeconds: sustainedLagSeconds
        )
        let snapshot = ComputeBudgetEvaluator.evaluate(
            telemetry: telemetry,
            settings: policy.computeProtection
        )
        budgetSnapshot = snapshot

        if snapshot.status.shouldAutoDisableAI && policy.isGranted(.localStyleTraining) {
            policy.setConsent(false, for: .localStyleTraining)
            policy.lastAutoDisabledForLagAt = Date()
            persistPolicy()
            stopFPSProbe()
            activeLagWarningBanner = snapshot.status.detailMessage
            statusToast = "检测到严重卡顿，已自动关闭本地 AI 分析"
        } else if snapshot.status.shouldPromptUserToDisableAI && policy.isGranted(.localStyleTraining) {
            activeLagWarningBanner = snapshot.status.detailMessage
        } else if snapshot.status == .ready {
            activeLagWarningBanner = nil
        }
    }

    private func startFPSProbe() {
        guard fpsDisplayLink == nil else { return }
        lastDisplayLinkTimestamp = 0
        smoothedFrameDuration = 1.0 / 60.0
        sustainedLagSeconds = 0
        let target = FPSDisplayLinkTarget { [weak self] link in
            MainActor.assumeIsolated {
                self?.handleFPSDisplayLink(link)
            }
        }
        let link = CADisplayLink(target: target, selector: #selector(FPSDisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        fpsDisplayLinkTarget = target
        fpsDisplayLink = link
    }

    private func stopFPSProbe() {
        fpsDisplayLink?.invalidate()
        fpsDisplayLink = nil
        fpsDisplayLinkTarget = nil
        lastDisplayLinkTimestamp = 0
        measuredFPS = nil
        sustainedLagSeconds = 0
    }

    private func handleFPSDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { lastDisplayLinkTimestamp = now }
        guard lastDisplayLinkTimestamp > 0 else { return }
        let dt = now - lastDisplayLinkTimestamp
        guard dt > 0.001, dt < 1.0 else { return }

        smoothedFrameDuration = smoothedFrameDuration * 0.85 + dt * 0.15
        let fps = min(120.0, max(1.0, 1.0 / smoothedFrameDuration))
        measuredFPS = fps

        if fps <= ComputeBudgetEvaluator.warningFPSThreshold {
            sustainedLagSeconds += dt
            if sustainedLagSeconds >= ComputeBudgetEvaluator.warningLagDurationSeconds {
                refreshBudgetSnapshot()
            }
        } else {
            if sustainedLagSeconds > 0 {
                sustainedLagSeconds = max(0, sustainedLagSeconds - dt * 2.0)
            }
        }
    }

    private func installSystemObservers() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshBudgetSnapshot()
            }
        })

        observers.append(center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshBudgetSnapshot()
            }
        })

        observers.append(center.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshBudgetSnapshot()
            }
        })

        observers.append(center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isUnderMemoryPressure = true
                self.refreshBudgetSnapshot()
                self.memoryPressureResetTask?.cancel()
                self.memoryPressureResetTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(45))
                    guard let self, !Task.isCancelled else { return }
                    self.isUnderMemoryPressure = false
                    self.refreshBudgetSnapshot()
                }
            }
        })
    }

    private static func readLiveTelemetry(
        isUnderMemoryPressure: Bool,
        isInteractiveBusy: Bool,
        measuredFPS: Double?,
        sustainedLagSeconds: Double
    ) -> ComputeTelemetryInput {
        let processInfo = ProcessInfo.processInfo
        let ramGB = Double(processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        let batteryState = UIDevice.current.batteryState
        let isCharging = (batteryState == .charging || batteryState == .full)
        return ComputeTelemetryInput(
            isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled,
            thermalLevel: ComputeThermalLevel(processInfoState: processInfo.thermalState),
            isUnderMemoryPressure: isUnderMemoryPressure,
            isInteractiveBusy: isInteractiveBusy,
            isChargingOrPluggedIn: isCharging,
            measuredFPS: measuredFPS,
            sustainedLagSeconds: sustainedLagSeconds,
            physicalMemoryGB: ramGB
        )
    }

    // MARK: - Local Personal Style Sample Capture

    /// Records the AI-recommended baseline immediately after the user commits Smart Auto-Enhance.
    public func noteAIRecommendationApplied(clipID: UUID, grade: PhotoGradeSettings) {
        guard policy.isGranted(.localStyleTraining) else { return }
        aiRecommendedGradeByClipID[clipID] = PersonalStyleGradeVector(from: grade)
    }

    /// Captures a local-only editing sample (histograms + RAW headroom + scene/time + sliders + beauty/body deltas)
    /// when a photo is exported or left after editing. Strictly obeys `LocalPrivacyPolicy` and `ComputeBudgetGuard`.
    public func capturePhotoSampleIfPermitted(
        clipID: UUID,
        filename: String,
        captureDate: Date?,
        beforeHistogram64: [Float],
        afterHistogram64: [Float],
        analysisProfile: PhotoAnalysisProfile?,
        finalGrade: PhotoGradeSettings
    ) {
        guard policy.canPerform(.localStyleTraining) else { return }
        refreshBudgetSnapshot()
        guard budgetSnapshot.isAllowedForRealtimeAnalysis else { return }
        guard finalGrade.isEdited else { return }

        let finalVector = PersonalStyleGradeVector(from: finalGrade)
        let beautyDelta = PhotoBeautyBodyDelta(from: finalGrade)

        let aiInitial = aiRecommendedGradeByClipID[clipID]
        let feedbackKind: PersonalStyleFeedbackKind
        if let aiInitial {
            let delta = finalVector.normalizedDistance(to: aiInitial)
            feedbackKind = delta <= 0.015 ? .aiAcceptedWithoutChanges : .aiSecondaryTweak
        } else {
            feedbackKind = .manualEdit
        }

        let signature = "\(clipID.uuidString)|\(feedbackKind.rawValue)|\(finalVector.exposure)|\(finalVector.contrast)|\(finalVector.highlights)|\(finalVector.shadows)|\(finalVector.temperature)|\(finalVector.saturation)|\(beautyDelta.meanSlimFace)|\(beautyDelta.meanSlimWaist)"
        guard lastLoggedSignatureByClipID[clipID] != signature else { return }
        lastLoggedSignatureByClipID[clipID] = signature

        let ext = (filename as NSString).pathExtension.lowercased()
        let isRAW = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "iiq", "3fr", "fff"].contains(ext)

        let beforeBins16 = Self.downsampleHistogramTo16(beforeHistogram64)
        let afterBins16 = afterHistogram64.isEmpty ? nil : Self.downsampleHistogramTo16(afterHistogram64)

        let rawHeadroomEV: Double
        if let analysis = analysisProfile {
            if isRAW {
                let overPotential = analysis.clipHigh > 0.02 ? 2.5 : 1.5
                let underPotential = analysis.darkRatio > 0.40 ? 3.0 : 2.0
                rawHeadroomEV = max(overPotential, underPotential)
            } else {
                rawHeadroomEV = 0.5
            }
        } else {
            rawHeadroomEV = isRAW ? 2.5 : 0.5
        }

        let beforeTone = PhotoToneStyleSummary(
            lumaHistogram16: beforeBins16,
            p05: analysisProfile?.p05 ?? 0.05,
            p25: analysisProfile?.p25 ?? 0.25,
            p50: analysisProfile?.p50 ?? 0.50,
            p75: analysisProfile?.p75 ?? 0.75,
            p95: analysisProfile?.p95 ?? 0.95,
            darkRatio: analysisProfile?.darkRatio ?? 0.20,
            brightRatio: analysisProfile?.brightRatio ?? 0.20,
            clipHigh: analysisProfile?.clipHigh ?? 0.0,
            clipLow: analysisProfile?.clipLow ?? 0.0,
            meanSaturation: analysisProfile?.meanSat ?? 0.25,
            warmthIndex: analysisProfile?.warmthIndex ?? 0.0,
            hueBandWeights8: analysisProfile?.bandWeights ?? Array(repeating: 0, count: 8),
            tonalKeyTag: analysisProfile?.detectedKey.rawValue ?? "balanced",
            isRAWSource: isRAW,
            estimatedRAWHeadroomEV: rawHeadroomEV
        )

        let afterTone: PhotoToneStyleSummary? = afterBins16.map { bins in
            PhotoToneStyleSummary(
                lumaHistogram16: bins,
                p05: beforeTone.p05,
                p25: beforeTone.p25,
                p50: beforeTone.p50,
                p75: beforeTone.p75,
                p95: beforeTone.p95,
                darkRatio: bins.prefix(4).reduce(0, +),
                brightRatio: bins.suffix(4).reduce(0, +),
                clipHigh: bins.last ?? 0,
                clipLow: bins.first ?? 0,
                meanSaturation: beforeTone.meanSaturation,
                warmthIndex: beforeTone.warmthIndex,
                hueBandWeights8: beforeTone.hueBandWeights8,
                tonalKeyTag: finalVector.exposure < -0.25 || finalVector.blacks < -15 ? "lowKey" : (finalVector.exposure > 0.25 ? "highKey" : "balanced"),
                isRAWSource: isRAW,
                estimatedRAWHeadroomEV: rawHeadroomEV
            )
        }

        var tags: [String] = []
        let faceCount = analysisProfile?.portraitContext.faceCount ?? finalGrade.liquify.faceAdjustments.count
        if (analysisProfile?.hasPortrait == true) || faceCount > 0 {
            tags.append(faceCount >= 2 ? "group" : "portrait")
            if finalVector.exposure >= 0.12 && finalVector.shadows >= 10 && finalVector.texture <= -4 {
                tags.append("sweetPortrait")
            }
        }
        if analysisProfile?.hasSky == true || finalGrade.masks.contains(where: { $0.kind == .sky }) {
            tags.append("sky")
            if !tags.contains("portrait") {
                tags.append("landscape")
            }
        }
        if tags.isEmpty {
            tags.append("general")
        }

        let captureHour = captureDate.map { Calendar.current.component(.hour, from: $0) }
        let retainsShadows = finalVector.shadows <= 5.0 && finalVector.blacks <= 0.0
        let moodHint: String
        if finalVector.isMonochrome {
            moodHint = "monochrome"
        } else if finalVector.exposure < -0.20 || finalVector.blacks <= -18 {
            moodHint = "moody"
        } else if finalVector.bloom >= 10 || (finalVector.exposure > 0.15 && finalVector.contrast <= -5) {
            moodHint = "airy"
        } else if finalVector.temperature >= 10 {
            moodHint = "warm"
        } else {
            moodHint = "neutral"
        }

        let context = PhotoContentContext(
            sceneTags: tags,
            faceCount: faceCount,
            captureHour: captureHour,
            captureTimeBucket: PhotoContentContext.timeBucket(forHour: captureHour),
            moodHint: moodHint,
            retainsShadows: retainsShadows
        )

        let sample = PersonalStyleSample(
            assetKey: clipID.uuidString,
            beforeTone: beforeTone,
            afterTone: afterTone,
            contentContext: context,
            appliedPresetID: finalGrade.activePresetID,
            finalGrade: finalVector,
            aiInitialGrade: aiInitial,
            beautyBodyPreference: beautyDelta,
            feedbackKind: feedbackKind
        )

        let policySnapshot = policy
        let store = sampleStore
        Task.detached(priority: .utility) { [weak self] in
            do {
                try store.append(sample, policy: policySnapshot)
                let updatedStats = store.computeStats()
                await MainActor.run { [weak self] in
                    self?.datasetStats = updatedStats
                }
            } catch {
                // Intentionally silent on consent denial or disk error; never blocks user editing.
            }
        }
    }

    private static func downsampleHistogramTo16(_ bins: [Float]) -> [Double] {
        guard !bins.isEmpty else { return Array(repeating: 0, count: 16) }
        let targetCount = 16
        var out = [Double](repeating: 0, count: targetCount)
        let bucketSize = Double(bins.count) / Double(targetCount)
        for i in 0..<targetCount {
            let start = Int((Double(i) * bucketSize).rounded(.down))
            let end = max(start + 1, min(bins.count, Int((Double(i + 1) * bucketSize).rounded(.down))))
            var sum = 0.0
            for idx in start..<end {
                sum += Double(max(0, bins[idx]))
            }
            out[i] = sum
        }
        let total = out.reduce(0, +)
        if total > 1e-6 {
            return out.map { $0 / total }
        }
        return out
    }

    // MARK: - P2 On-Device Personal Style Model Training, Branching & Sync

    public func preparePersonalModelTraining() {
        guard policy.canPerform(.localStyleTraining) else {
            lastTrainingNotice = "请先在「AI 隐私与算力保护」中显式开启「本地个性化 AI 训练」。"
            return
        }
        refreshBudgetSnapshot()
        guard budgetSnapshot.isAllowedForBackgroundTraining else {
            lastTrainingNotice = "当前处于算力保护状态（\(budgetSnapshot.status.shortBadgeTitle)），暂缓训练以保证流畅度与续航。"
            return
        }
        let samples = sampleStore.loadAll()
        let plan = PersonalStyleTrainer.analyzeTrainingPlan(samples: samples, existingModels: personalModels)
        pendingTrainingPlan = plan
        switch plan.action {
        case .insufficientSamples(let have, let required):
            lastTrainingNotice = "当前已采集 \(have) 条本地样本，至少需要 \(required) 条修图记录即可首次训练。"
        case .createFirstModel(_, let summary):
            lastTrainingNotice = summary
        case .mergeIntoExisting(_, _, _, let summary):
            lastTrainingNotice = summary
        case .promptBranchOrMerge(_, _, _, _, let reason):
            lastTrainingNotice = reason
        }
    }

    public func dismissPendingTrainingPlan() {
        pendingTrainingPlan = nil
    }

    public func executeTrainingCreateNew(name: String, origin: PersonalStyleOrigin = .personalTrained) {
        guard policy.canPerform(.localStyleTraining) else {
            lastTrainingNotice = "未获得本地训练授权。"
            return
        }
        refreshBudgetSnapshot()
        guard budgetSnapshot.isAllowedForBackgroundTraining else {
            lastTrainingNotice = "当前算力受限（\(budgetSnapshot.status.shortBadgeTitle)），已暂停训练。"
            return
        }
        isTrainingPersonalModel = true
        let store = sampleStore
        let mStore = modelStore
        let hasExisting = !personalModels.isEmpty
        Task.detached(priority: .utility) { [weak self] in
            let all = store.loadAll().sorted { $0.capturedAt < $1.capturedAt }
            let trainingSlice = hasExisting ? Array(all.suffix(min(all.count, 16))) : all
            guard !trainingSlice.isEmpty else {
                await MainActor.run { [weak self] in
                    self?.isTrainingPersonalModel = false
                    self?.lastTrainingNotice = "暂无可用本地样本。"
                }
                return
            }
            let trained = PersonalStyleTrainer.trainNewModel(from: trainingSlice, name: name, origin: origin)
            let updatedList = (try? mStore.upsert(trained)) ?? mStore.loadAll()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.personalModels = updatedList
                self.pendingTrainingPlan = nil
                self.isTrainingPersonalModel = false
                self.lastTrainingNotice = "已完成端侧训练，新增「\(trained.name)」(v\(trained.version) · \(trained.sampleCount) 样本)。"
                self.statusToast = "已生成个人风格模型「\(trained.name)」"
            }
        }
    }

    public func executeTrainingMerge(into modelID: UUID) {
        guard policy.canPerform(.localStyleTraining) else {
            lastTrainingNotice = "未获得本地训练授权。"
            return
        }
        guard let existing = personalModels.first(where: { $0.id == modelID }) else { return }
        refreshBudgetSnapshot()
        guard budgetSnapshot.isAllowedForBackgroundTraining else {
            lastTrainingNotice = "当前算力受限（\(budgetSnapshot.status.shortBadgeTitle)），已暂停训练。"
            return
        }
        isTrainingPersonalModel = true
        let store = sampleStore
        let mStore = modelStore
        Task.detached(priority: .utility) { [weak self] in
            let all = store.loadAll().sorted { $0.capturedAt < $1.capturedAt }
            let recent = Array(all.suffix(min(all.count, 16)))
            let refined = PersonalStyleTrainer.mergeAndRefine(existing: existing, with: recent)
            let updatedList = (try? mStore.upsert(refined)) ?? mStore.loadAll()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.personalModels = updatedList
                self.pendingTrainingPlan = nil
                self.isTrainingPersonalModel = false
                self.lastTrainingNotice = "已融合二次微调与近期样本，更新「\(refined.name)」至 v\(refined.version)。"
                self.statusToast = "已更新模型「\(refined.name)」至 v\(refined.version)"
            }
        }
    }

    public func renamePersonalModel(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var target = personalModels.first(where: { $0.id == id }) else { return }
        target.name = trimmed
        target.updatedAt = Date()
        if let updated = try? modelStore.upsert(target) {
            personalModels = updated
        }
    }

    public func deletePersonalModel(id: UUID) {
        if let updated = try? modelStore.delete(id: id) {
            personalModels = updated
        }
    }

    public func prepareWeightPackExportURL(modelID: UUID, asBaseModel: Bool) -> URL? {
        guard let model = personalModels.first(where: { $0.id == modelID }) else { return nil }
        return try? modelStore.exportWeightPackURL(for: model, asBaseModel: asBaseModel)
    }

    public func importWeightPack(from url: URL) throws -> PersonalStyleModel {
        let imported = try modelStore.importWeightPack(from: url)
        personalModels = modelStore.loadAll()
        statusToast = "已导入权重模型「\(imported.name)」"
        return imported
    }

    public func reloadPersonalModels() {
        personalModels = modelStore.loadAll()
    }

    @discardableResult
    public func mergePersonalModelsFromLAN(remote: [PersonalStyleModel]) throws -> PersonalStyleModelMergeResult {
        let result = try modelStore.mergeAndSave(remote: remote)
        personalModels = result.mergedModels
        return result
    }

    public func uploadWeightPackToConfiguredEndpoint(modelID: UUID, asBaseModel: Bool) async -> String {
        guard policy.canUpload(scope: .cloudWeightSync) else {
            return "未开启「个人模型权重云端同步」授权，已阻止上传。"
        }
        let rawEndpoint = policy.cloudEndpoints.weightSyncEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpointURL = URL(string: rawEndpoint), let scheme = endpointURL.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return "请先在 local_policy.json 中配置有效的权重同步地址。"
        }
        guard let fileURL = prepareWeightPackExportURL(modelID: modelID, asBaseModel: asBaseModel),
              let payload = try? Data(contentsOf: fileURL) else {
            return "打包模型权重失败。"
        }
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        do {
            let (_, response) = try await URLSession.shared.upload(for: request, from: payload)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return "已将模型权重上传至你配置的云盘地址（HTTP \(http.statusCode)）。"
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            return "云端返回状态码 \(code)，请检查你的同步链接配置。"
        } catch {
            return "上传失败：\(error.localizedDescription)"
        }
    }

    public func buildToneAndContext(
        filename: String,
        captureDate: Date?,
        beforeHistogram64: [Float],
        analysisProfile: PhotoAnalysisProfile?,
        currentGrade: PhotoGradeSettings
    ) -> (PhotoToneStyleSummary, PhotoContentContext) {
        let ext = (filename as NSString).pathExtension.lowercased()
        let isRAW = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "iiq", "3fr", "fff"].contains(ext)
        let beforeBins16 = Self.downsampleHistogramTo16(beforeHistogram64)
        let rawHeadroomEV: Double = isRAW ? 2.5 : 0.5
        let tone = PhotoToneStyleSummary(
            lumaHistogram16: beforeBins16,
            p05: analysisProfile?.p05 ?? 0.05,
            p25: analysisProfile?.p25 ?? 0.25,
            p50: analysisProfile?.p50 ?? 0.50,
            p75: analysisProfile?.p75 ?? 0.75,
            p95: analysisProfile?.p95 ?? 0.95,
            darkRatio: analysisProfile?.darkRatio ?? 0.20,
            brightRatio: analysisProfile?.brightRatio ?? 0.20,
            clipHigh: analysisProfile?.clipHigh ?? 0.0,
            clipLow: analysisProfile?.clipLow ?? 0.0,
            meanSaturation: analysisProfile?.meanSat ?? 0.25,
            warmthIndex: analysisProfile?.warmthIndex ?? 0.0,
            hueBandWeights8: analysisProfile?.bandWeights ?? Array(repeating: 0, count: 8),
            tonalKeyTag: analysisProfile?.detectedKey.rawValue ?? "balanced",
            isRAWSource: isRAW,
            estimatedRAWHeadroomEV: rawHeadroomEV
        )
        var tags: [String] = []
        let faceCount = analysisProfile?.portraitContext.faceCount ?? currentGrade.liquify.faceAdjustments.count
        if (analysisProfile?.hasPortrait == true) || faceCount > 0 {
            tags.append(faceCount >= 2 ? "group" : "portrait")
        }
        if analysisProfile?.hasSky == true || currentGrade.masks.contains(where: { $0.kind == .sky }) {
            tags.append("sky")
            if !tags.contains("portrait") { tags.append("landscape") }
        }
        if tags.isEmpty { tags.append("general") }
        let captureHour = captureDate.map { Calendar.current.component(.hour, from: $0) }
        let context = PhotoContentContext(
            sceneTags: tags,
            faceCount: faceCount,
            captureHour: captureHour,
            captureTimeBucket: PhotoContentContext.timeBucket(forHour: captureHour),
            moodHint: "neutral",
            retainsShadows: false
        )
        return (tone, context)
    }

    // MARK: - P5 Cloud Tiered Model Hub & Camera Adapter Packs

    public var devicePhysicalMemoryGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
    }

    public var deviceAvailableStorageGB: Double {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? homeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return Double(important) / (1024.0 * 1024.0 * 1024.0)
            }
            if let cap = values.volumeAvailableCapacity, cap > 0 {
                return Double(cap) / (1024.0 * 1024.0 * 1024.0)
            }
        }
        return 16.0
    }

    public var totalInstalledModelsBytes: Int64 {
        installedModels.reduce(0) { $0 + $1.diskBytes }
    }

    public var totalInstalledAdaptersBytes: Int64 {
        installedCameraAdapters.reduce(0) { $0 + $1.diskBytes }
    }

    /// Highest-tier installed Video Precision Tracking model (fulfills P4 `.cloudPrecisionReserved` slot).
    public var installedPrecisionTrackingModel: InstalledAIModelRecord? {
        let matching = installedModels.filter { $0.descriptor.category == .videoPrecisionTracking }
        let rank: (AIModelSizeTier) -> Int = { tier in
            switch tier {
            case .large: return 3
            case .medium: return 2
            case .small: return 1
            }
        }
        return matching.max { rank($0.descriptor.tier) < rank($1.descriptor.tier) }
    }

    public func isModelInstalled(_ id: String) -> Bool {
        installedModels.contains { $0.id == id }
    }

    public func installedModelRecord(_ id: String) -> InstalledAIModelRecord? {
        installedModels.first { $0.id == id }
    }

    public func isCameraAdapterInstalled(_ id: String) -> Bool {
        installedCameraAdapters.contains { $0.id == id }
    }

    public func compatibility(for model: CloudAIModelDescriptor) -> DeviceCompatibilityAssessment {
        CloudModelDeviceEvaluator.evaluate(
            model: model,
            physicalMemoryGB: devicePhysicalMemoryGB,
            availableStorageGB: deviceAvailableStorageGB,
            thermalLevel: budgetSnapshot.telemetry.thermalLevel,
            isLowPowerMode: budgetSnapshot.telemetry.isLowPowerModeEnabled
        )
    }

    private func resolveCloudCatalogURL(explicitRaw: String, defaultFilename: String) -> URL? {
        let trimmed = explicitRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            return url
        }
        let rootTrimmed = policy.cloudEndpoints.cloudDriveRootURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rootTrimmed.isEmpty,
           var rootURL = URL(string: rootTrimmed),
           let scheme = rootURL.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            rootURL.appendPathComponent(defaultFilename)
            return rootURL
        }
        return nil
    }

    public func refreshCloudModelCatalog() async {
        guard policy.canPerform(.cloudDriveModelHub) else {
            modelHubNotice = "请先在「隐私与算力」页开启「云盘模型库与相机补丁包」授权后再拉取云端清单。"
            return
        }
        guard let url = resolveCloudCatalogURL(explicitRaw: policy.cloudEndpoints.modelCatalogURL, defaultFilename: "model_catalog.json") else {
            modelHubNotice = "未在 local_policy.json 中配置有效的模型分级清单 URL，当前展示内置离线初始清单。"
            return
        }
        isRefreshingModelCatalog = true
        defer { isRefreshingModelCatalog = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                modelHubNotice = "云端清单返回 HTTP \(http.statusCode)，已保留当前清单。"
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(CloudModelCatalogManifest.self, from: data)
            var merged = manifest.models
            let remoteIDs = Set(merged.map(\.id))
            for starter in CloudModelHubDefaults.starterModels where !remoteIDs.contains(starter.id) {
                merged.append(starter)
            }
            modelCatalog = merged
            modelCatalogSourceLabel = manifest.catalogTitle.isEmpty ? "个人云盘清单" : manifest.catalogTitle
            modelHubNotice = "已从个人云盘同步 \(manifest.models.count) 个分级模型条目。"
            statusToast = "云端模型清单已更新"
        } catch {
            modelHubNotice = "拉取云端清单失败：\(error.localizedDescription)"
        }
    }

    public func installModel(_ descriptor: CloudAIModelDescriptor) async {
        guard installingModelID == nil else { return }
        if descriptor.isPaidTierReserved {
            modelHubNotice = "「\(descriptor.name)」为未来摄影大师付费服务预留接口，当前仅展示规格预览。"
            return
        }
        let assess = compatibility(for: descriptor)
        if !assess.fitsInFreeStorage {
            modelHubNotice = assess.summary
            return
        }

        var remoteData: Data? = nil
        var sourceLabel = "内置初始规格包"
        if let rawURL = descriptor.downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            guard policy.canPerform(.cloudDriveModelHub) else {
                modelHubNotice = "下载远程模型需先开启「云盘模型库与相机补丁包」授权。"
                return
            }
            guard let targetURL = URL(string: rawURL),
                  let scheme = targetURL.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else {
                modelHubNotice = "模型下载地址无效，请检查清单配置。"
                return
            }
            installingModelID = descriptor.id
            defer { installingModelID = nil }
            do {
                var request = URLRequest(url: targetURL)
                request.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    modelHubNotice = "模型下载失败（HTTP \(http.statusCode)）。"
                    return
                }
                remoteData = data
                sourceLabel = "个人云盘下载"
            } catch {
                modelHubNotice = "模型下载失败：\(error.localizedDescription)"
                return
            }
        } else {
            installingModelID = descriptor.id
        }
        defer { installingModelID = nil }

        do {
            installedModels = try cloudModelStore.install(
                descriptor: descriptor,
                payloadData: remoteData,
                sourceLabel: sourceLabel
            )
            modelHubNotice = "已安装「\(descriptor.name)」（\(descriptor.tier.shortLabel) · 约 \(Int(descriptor.sizeMB)) MB）。"
            statusToast = "已安装 \(descriptor.name)"
        } catch {
            modelHubNotice = "安装失败：\(error.localizedDescription)"
        }
    }

    public func uninstallModel(id: String) {
        let name = installedModels.first(where: { $0.id == id })?.descriptor.name ?? "模型"
        do {
            installedModels = try cloudModelStore.uninstall(id: id)
            modelHubNotice = "已卸载「\(name)」并释放本地存储空间。"
            statusToast = "已卸载 \(name)"
        } catch {
            modelHubNotice = "卸载失败：\(error.localizedDescription)"
        }
    }

    public func benchmarkModel(_ descriptor: CloudAIModelDescriptor) async {
        guard benchmarkingModelID == nil else { return }
        benchmarkingModelID = descriptor.id
        let ramGB = devicePhysicalMemoryGB
        let result = await Task.detached(priority: .userInitiated) {
            CloudModelDeviceEvaluator.runOnDeviceBenchmark(for: descriptor, physicalMemoryGB: ramGB)
        }.value
        benchmarkingModelID = nil
        latestBenchmarkByModelID[descriptor.id] = result
        if isModelInstalled(descriptor.id), let updated = try? cloudModelStore.updateBenchmark(result) {
            installedModels = updated
        }
        modelHubNotice = "【\(descriptor.name)】\(result.summary)"
    }

    public func refreshCameraAdapterCatalog() async {
        guard policy.canPerform(.cloudDriveModelHub) else {
            cameraAdapterNotice = "请先在「隐私与算力」页开启「云盘模型库与相机补丁包」授权后再拉取云端补丁清单。"
            return
        }
        guard let url = resolveCloudCatalogURL(explicitRaw: policy.cloudEndpoints.cameraAdapterCatalogURL, defaultFilename: "camera_adapters.json") else {
            cameraAdapterNotice = "未在 local_policy.json 中配置有效的相机补丁包清单 URL，当前展示内置离线清单。"
            return
        }
        isRefreshingAdapterCatalog = true
        defer { isRefreshingAdapterCatalog = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                cameraAdapterNotice = "云端补丁清单返回 HTTP \(http.statusCode)，已保留当前清单。"
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(CameraAdapterCatalogManifest.self, from: data)
            var merged = CloudModelHubDefaults.starterCameraAdapters.filter { $0.isBuiltInReady }
            let builtInIDs = Set(merged.map(\.id))
            for item in manifest.adapters where !builtInIDs.contains(item.id) {
                merged.append(item)
            }
            let remoteIDs = Set(merged.map(\.id))
            for starter in CloudModelHubDefaults.starterCameraAdapters where !starter.isBuiltInReady && !remoteIDs.contains(starter.id) {
                merged.append(starter)
            }
            cameraAdapterCatalog = merged
            cameraAdapterSourceLabel = manifest.catalogTitle.isEmpty ? "个人云盘清单" : manifest.catalogTitle
            cameraAdapterNotice = "已同步 \(manifest.adapters.count) 个相机格式补丁包条目。"
            statusToast = "相机补丁包清单已更新"
        } catch {
            cameraAdapterNotice = "拉取相机补丁包清单失败：\(error.localizedDescription)"
        }
    }

    public func installCameraAdapter(_ descriptor: CameraAdapterPackDescriptor) async {
        guard !descriptor.isBuiltInReady, installingAdapterID == nil else { return }
        var remoteData: Data? = nil
        var sourceLabel = "内置补丁配置包"
        if let rawURL = descriptor.downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            guard policy.canPerform(.cloudDriveModelHub) else {
                cameraAdapterNotice = "下载远程相机补丁包需先开启「云盘模型库与相机补丁包」授权。"
                return
            }
            guard let targetURL = URL(string: rawURL),
                  let scheme = targetURL.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else {
                cameraAdapterNotice = "相机补丁包下载地址无效。"
                return
            }
            installingAdapterID = descriptor.id
            defer { installingAdapterID = nil }
            do {
                var request = URLRequest(url: targetURL)
                request.timeoutInterval = 20
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    cameraAdapterNotice = "下载补丁包失败（HTTP \(http.statusCode)）。"
                    return
                }
                remoteData = data
                sourceLabel = "个人云盘下载"
            } catch {
                cameraAdapterNotice = "下载补丁包失败：\(error.localizedDescription)"
                return
            }
        } else {
            installingAdapterID = descriptor.id
        }
        defer { installingAdapterID = nil }

        do {
            installedCameraAdapters = try cameraAdapterStore.install(
                descriptor: descriptor,
                payloadData: remoteData,
                sourceLabel: sourceLabel
            )
            cameraAdapterNotice = "已安装「\(descriptor.name)」（支持 \(descriptor.supportedExtensions.joined(separator: " / "))）。"
            statusToast = "已安装 \(descriptor.vendor.displayName) 补丁包"
        } catch {
            cameraAdapterNotice = "安装补丁包失败：\(error.localizedDescription)"
        }
    }

    public func uninstallCameraAdapter(id: String) {
        let name = installedCameraAdapters.first(where: { $0.id == id })?.descriptor.name ?? "补丁包"
        do {
            installedCameraAdapters = try cameraAdapterStore.uninstall(id: id)
            cameraAdapterNotice = "已卸载「\(name)」并释放本地空间。"
            statusToast = "已卸载 \(name)"
        } catch {
            cameraAdapterNotice = "卸载补丁包失败：\(error.localizedDescription)"
        }
    }

    public func importCameraAdapterPack(from url: URL) {
        do {
            let imported = try cameraAdapterStore.importAdapterPack(from: url)
            installedCameraAdapters = cameraAdapterStore.loadInstalled()
            if !cameraAdapterCatalog.contains(where: { $0.id == imported.id }) {
                cameraAdapterCatalog.append(imported)
            }
            cameraAdapterNotice = "已导入「\(imported.name)」（\(imported.supportedExtensions.joined(separator: " / "))）。"
            statusToast = "已导入相机补丁包"
        } catch {
            cameraAdapterNotice = "导入失败：请确认文件为合法的 .veyoadapter.json 格式（\(error.localizedDescription)）。"
        }
    }

    public func prepareCameraAdapterExportURL(id: String) -> URL? {
        try? cameraAdapterStore.prepareExportURL(for: id)
    }
}

private final class FPSDisplayLinkTarget: NSObject {
    private let onTick: (CADisplayLink) -> Void

    init(onTick: @escaping (CADisplayLink) -> Void) {
        self.onTick = onTick
    }

    @objc func tick(_ link: CADisplayLink) {
        onTick(link)
    }
}
