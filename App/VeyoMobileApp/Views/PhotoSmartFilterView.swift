import ImageIO
import Photos
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

private enum SmartFilterTab: String, CaseIterable, Identifiable {
    case all
    case passed
    case rejected

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "全部"
        case .passed: "通过"
        case .rejected: "淘汰"
        }
    }
}

private enum SwipeControlMode: String, CaseIterable, Identifiable {
    case rapidCull
    case browse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rapidCull: "左右快筛"
        case .browse: "左右切图"
        }
    }

    var hint: String {
        switch self {
        case .rapidCull: "右滑保留 · 左滑淘汰 · 自动切下一张"
        case .browse: "左右滑切图 · 上滑保留 · 下滑淘汰"
        }
    }
}

private struct FaceRegistrationTarget: Identifiable {
    let id = UUID()
    let assetID: UUID
    let face: DetectedFaceFocusResult
    let existingMatch: FaceMatchResult?
    let similarPhotoCount: Int
}

private enum RegisteredPersonStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("VeyoMobile", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("registered_persons.json")
    }

    static func load() -> [RegisteredPersonProfile] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([RegisteredPersonProfile].self, from: data) else {
            return []
        }
        return decoded
    }

    static func save(_ profiles: [RegisteredPersonProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Dedicated Smart Photo Filter (智能筛选) page with:
/// - Pre-culling scene mode selector (人像筛选 / 风景筛选 / 全部筛选)
/// - Rapid left/right swipe culling & browsing gestures with haptic feedback + undo
/// - Leica-style 1:1 face crops, 跑焦 badges, 忽略背景路人, 闭眼检测
/// - On-device Face Registration & Naming (VNFeaturePrintObservation) + Filter by Person
struct PhotoSmartFilterView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DarkroomViewModel

    @State private var hasStartedSession = false
    @State private var options = PhotoFilterOptions()
    @State private var swipeMode: SwipeControlMode = .rapidCull
    @State private var activeFilterTab: SmartFilterTab = .all

    @State private var resultsByID: [UUID: PhotoFocusAnalysisResult] = [:]
    @State private var manualOverrides: [UUID: Bool] = [:]
    @State private var undoStack: [(id: UUID, previousOverride: Bool?)] = []
    @State private var selectedItemID: UUID?
    @State private var previewImages: [UUID: UIImage] = [:]

    // Drag gesture state for fluid card swipe
    @State private var dragOffset: CGSize = .zero

    // Registered faces / persons state
    @State private var registeredPersons: [RegisteredPersonProfile] = []
    @State private var selectedPersonFilterID: UUID?
    @State private var faceMatchesByAsset: [UUID: [Int: FaceMatchResult]] = [:]
    @State private var registrationTarget: FaceRegistrationTarget?
    @State private var isShowingPersonManager = false

    @State private var isAnalyzing = false
    @State private var analyzedCount = 0
    @State private var totalToAnalyze = 0
    @State private var analysisTask: Task<Void, Never>?
    @State private var isShowingRemoveDialog = false
    @State private var isPerformingBatchAction = false
    @State private var statusBanner: String?

    private var photoItems: [MediaBinItem] {
        viewModel.mediaItems.filter { $0.assetType == .photo && $0.availability == .available }
    }

    /// Items scoped by scene mode (Portrait / Landscape / All) and optional registered person filter.
    private var modeScopedItems: [MediaBinItem] {
        photoItems.filter { item in
            if let personID = selectedPersonFilterID {
                let matches = faceMatchesByAsset[item.id] ?? [:]
                guard matches.values.contains(where: { $0.personID == personID }) else {
                    return false
                }
            }
            guard let res = resultsByID[item.id] else {
                // Keep unanalyzed items visible while scanning so user can see progress
                return selectedPersonFilterID == nil
            }
            switch options.sceneMode {
            case .all:
                return true
            case .portrait:
                return res.isPortraitPhoto(ignoreBackgroundFaces: options.ignoreBackgroundFaces)
            case .landscape:
                return !res.isPortraitPhoto(ignoreBackgroundFaces: options.ignoreBackgroundFaces)
            }
        }
    }

    private func decision(for id: UUID) -> PhotoFilterDecision? {
        guard let result = resultsByID[id] else { return nil }
        let base = result.evaluate(with: options)
        if let manual = manualOverrides[id] {
            return PhotoFilterDecision(
                passed: manual,
                reason: manual ? "已手动保留（覆盖自动判定）" : "已手动淘汰（覆盖自动判定）",
                headlineScore: base.headlineScore,
                evaluatedCategory: base.evaluatedCategory,
                sceneTag: base.sceneTag,
                secondaryTags: base.secondaryTags,
                evaluatedFaceCount: base.evaluatedFaceCount,
                sharpFaceCount: base.sharpFaceCount,
                closedEyeCount: base.closedEyeCount,
                ignoredBackgroundCount: base.ignoredBackgroundCount
            )
        }
        return base
    }

    private var passedItems: [MediaBinItem] {
        modeScopedItems.filter { decision(for: $0.id)?.passed == true }
    }

    private var rejectedItems: [MediaBinItem] {
        modeScopedItems.filter { decision(for: $0.id)?.passed == false }
    }

    private var displayedItems: [MediaBinItem] {
        switch activeFilterTab {
        case .all:
            modeScopedItems
        case .passed:
            passedItems
        case .rejected:
            rejectedItems
        }
    }

    private var currentIndex: Int? {
        guard let id = selectedItemID else { return displayedItems.isEmpty ? nil : 0 }
        return displayedItems.firstIndex(where: { $0.id == id }) ?? (displayedItems.isEmpty ? nil : 0)
    }

    private var currentItem: MediaBinItem? {
        guard let idx = currentIndex, displayedItems.indices.contains(idx) else { return nil }
        return displayedItems[idx]
    }

    private func photoCount(forPersonID personID: UUID) -> Int {
        faceMatchesByAsset.values.reduce(0) { acc, dict in
            acc + (dict.values.contains(where: { $0.personID == personID }) ? 1 : 0)
        }
    }

    var body: some View {
        ZStack {
            VeyoTheme.canvas.ignoresSafeArea()

            if !hasStartedSession {
                preCullingSetupView
            } else {
                activeCullingWorkspace
            }

            if let banner = statusBanner {
                VStack {
                    Text(banner)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.surface.opacity(0.95), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.75), lineWidth: 1))
                        .padding(.top, 54)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            registeredPersons = RegisteredPersonStore.load()
            if selectedItemID == nil {
                selectedItemID = photoItems.first?.id
            }
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
        }
        .sheet(item: $registrationTarget) { target in
            FaceRegistrationSheet(
                target: target,
                registeredPersons: registeredPersons,
                onConfirmMatch: { personID in
                    confirmFaceMatch(assetID: target.assetID, face: target.face, personID: personID)
                },
                onRejectMatch: { personID in
                    rejectFaceMatch(assetID: target.assetID, face: target.face, personID: personID)
                },
                onRegisterNew: { name in
                    registerNewPerson(
                        name: name,
                        from: target.face,
                        assetID: target.assetID,
                        rejectingFalseMatchPersonID: target.existingMatch?.personID
                    )
                },
                onAttachToExisting: { personID in
                    attachFace(
                        target.face,
                        assetID: target.assetID,
                        toPersonID: personID,
                        rejectingPreviousPersonID: target.existingMatch?.personID
                    )
                },
                onRenameExisting: { personID, newName in
                    renamePerson(personID: personID, newName: newName)
                },
                onDeleteExisting: { personID in
                    deletePerson(personID: personID)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingPersonManager) {
            RegisteredPersonManagerSheet(
                persons: registeredPersons,
                photoCountProvider: { photoCount(forPersonID: $0) },
                onRename: { id, name in renamePerson(personID: id, newName: name) },
                onDelete: { id in deletePerson(personID: id) },
                onFilterByPerson: { id in
                    selectedPersonFilterID = id
                    isShowingPersonManager = false
                    syncSelectionToDisplayed()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            "移除 \(rejectedItems.count) 张未通过筛选的照片",
            isPresented: $isShowingRemoveDialog,
            titleVisibility: .visible
        ) {
            Button("仅从当前相册移除（保留原档）") {
                removeRejected(deleteOriginals: false)
            }
            Button("同时删除原始文件", role: .destructive) {
                removeRejected(deleteOriginals: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前处于「\(options.sceneMode.title) · \(options.intensity.title)」，将移除所有未通过（含手动淘汰）的照片。")
        }
    }

    // MARK: - Stage 0: Pre-Culling Scene Mode Setup

    private var preCullingSetupView: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                        Text("返回")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                if !registeredPersons.isEmpty {
                    Button {
                        isShowingPersonManager = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                            Text("人物库 (\(registeredPersons.count))")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(VeyoTheme.accent)
                            Text("智能选片工作流")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                        }
                        Text("先选择本轮筛选环节，系统将按场景启用对应的对焦、锐度与人物识别引擎。")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    .padding(.top, 8)

                    // 3 Scene Mode Cards
                    VStack(spacing: 10) {
                        ForEach(PhotoFilterSceneMode.allCases) { mode in
                            let selected = options.sceneMode == mode
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    options.sceneMode = mode
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(selected ? VeyoTheme.accent.opacity(0.22) : VeyoTheme.controlSurface)
                                            .frame(width: 46, height: 46)
                                        Image(systemName: mode.iconName)
                                            .font(.system(size: 20, weight: .semibold))
                                            .foregroundStyle(selected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(mode.title)
                                                .font(.subheadline.weight(.bold))
                                                .foregroundStyle(VeyoTheme.textPrimary)
                                            if mode == .all {
                                                Text("推荐")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(VeyoTheme.onAccent)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(VeyoTheme.accent, in: Capsule())
                                            }
                                        }
                                        Text(mode.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(VeyoTheme.textSecondary)
                                            .multilineTextAlignment(.leading)
                                    }

                                    Spacer()

                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 20))
                                        .foregroundStyle(selected ? VeyoTheme.accent : VeyoTheme.textMuted)
                                }
                                .padding(12)
                                .background(
                                    selected ? VeyoTheme.surface : VeyoTheme.surface.opacity(0.55),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(selected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: selected ? 1.6 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Intensity Selector
                    VStack(alignment: .leading, spacing: 8) {
                        Text("筛选强度")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textSecondary)

                        HStack(spacing: 4) {
                            ForEach(PhotoFilterIntensity.allCases) { level in
                                let active = options.intensity == level
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        options.intensity = level
                                    }
                                } label: {
                                    Text(level.title)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            active ? VeyoTheme.accent : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))

                        Text(options.intensity.ruleDescription(for: options.sceneMode))
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }

                    // Portrait Smart Options
                    if options.sceneMode != .landscape {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("人像智能增强")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(VeyoTheme.textSecondary)

                            HStack(spacing: 8) {
                                toggleChip(
                                    icon: "person.2.slash",
                                    label: "忽略背景路人",
                                    isOn: options.ignoreBackgroundFaces
                                ) {
                                    options.ignoreBackgroundFaces.toggle()
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }

                                toggleChip(
                                    icon: "eye.slash",
                                    label: "闭眼检测",
                                    isOn: options.checkClosedEyes
                                ) {
                                    options.checkClosedEyes.toggle()
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                            }
                        }
                    }

                    // Swipe Gesture Preference
                    VStack(alignment: .leading, spacing: 8) {
                        Text("快筛手势模式")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textSecondary)

                        HStack(spacing: 8) {
                            ForEach(SwipeControlMode.allCases) { mode in
                                let active = swipeMode == mode
                                Button {
                                    swipeMode = mode
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(mode.title)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        Text(mode.hint)
                                            .font(.system(size: 10))
                                            .foregroundStyle(active ? VeyoTheme.onAccent.opacity(0.85) : VeyoTheme.textSecondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(
                                        active ? VeyoTheme.accent : VeyoTheme.surface,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(active ? VeyoTheme.accent : VeyoTheme.border, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }

            // Launch CTA
            VStack(spacing: 6) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        hasStartedSession = true
                    }
                    if selectedItemID == nil {
                        selectedItemID = photoItems.first?.id
                    }
                    if resultsByID.isEmpty && !photoItems.isEmpty {
                        startAnalysis(forceAll: false)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text(photoItems.isEmpty ? "当前相册暂无照片" : "开始\(options.sceneMode.title)（共 \(photoItems.count) 张）")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(photoItems.isEmpty ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        photoItems.isEmpty ? VeyoTheme.controlSurface : VeyoTheme.accent,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(photoItems.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .padding(.top, 8)
            .background(VeyoTheme.canvas)
        }
    }

    // MARK: - Stage 1: Active Fast-Swipe Culling Workspace

    private var activeCullingWorkspace: some View {
        VStack(spacing: 8) {
            topHeaderBar
                .padding(.horizontal, 14)
                .padding(.top, 6)

            controlsPanel
                .padding(.horizontal, 14)

            if options.sceneMode != .landscape && !registeredPersons.isEmpty {
                personFilterBar
                if let selectedID = selectedPersonFilterID,
                   let selectedPerson = registeredPersons.first(where: { $0.id == selectedID }) {
                    personQuickActionBar(person: selectedPerson)
                }
            }

            if photoItems.isEmpty {
                emptyPhotosView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let item = currentItem {
                    heroInspectionStage(item: item)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 14)
                } else {
                    emptyFilteredTabView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                photoFilmstripBar
                bottomBatchActionBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Top Header

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            Button {
                analysisTask?.cancel()
                dismiss()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                    Text("返回")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)

            // Inline Scene Mode Switcher (人像 / 风景 / 全部)
            HStack(spacing: 2) {
                ForEach(PhotoFilterSceneMode.allCases) { mode in
                    let active = options.sceneMode == mode
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.15)) {
                            options.sceneMode = mode
                            if mode == .landscape {
                                selectedPersonFilterID = nil
                            }
                            syncSelectionToDisplayed()
                        }
                    } label: {
                        Text(mode.shortTitle)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(active ? VeyoTheme.accent : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(VeyoTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))

            Spacer()

            // Undo last quick swipe
            if !undoStack.isEmpty {
                Button {
                    performUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(7)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
            }

            // Person library button
            if options.sceneMode != .landscape {
                Button {
                    isShowingPersonManager = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "person.crop.circle")
                            .font(.caption.weight(.semibold))
                        Text("\(registeredPersons.count)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(registeredPersons.isEmpty ? VeyoTheme.textSecondary : VeyoTheme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Re-scan / Stop
            Button {
                if isAnalyzing {
                    analysisTask?.cancel()
                    isAnalyzing = false
                } else {
                    startAnalysis(forceAll: true)
                }
            } label: {
                HStack(spacing: 3) {
                    if isAnalyzing {
                        ProgressView().scaleEffect(0.65).tint(VeyoTheme.accent)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(7)
                .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(photoItems.isEmpty)
        }
    }

    // MARK: - Intensity & Rule Controls

    private var controlsPanel: some View {
        VStack(spacing: 6) {
            // 3-tier intensity segmented control
            HStack(spacing: 4) {
                ForEach(PhotoFilterIntensity.allCases) { level in
                    let active = options.intensity == level
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            options.intensity = level
                        }
                    } label: {
                        Text(level.title)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                active ? VeyoTheme.accent : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))

            // Option pills + Result Filter Tabs
            HStack(spacing: 5) {
                if options.sceneMode != .landscape {
                    toggleChip(
                        icon: "person.2.slash",
                        label: "忽略背景路人",
                        isOn: options.ignoreBackgroundFaces
                    ) {
                        options.ignoreBackgroundFaces.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }

                    toggleChip(
                        icon: "eye.slash",
                        label: "闭眼",
                        isOn: options.checkClosedEyes
                    ) {
                        options.checkClosedEyes.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "mountain.2.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(VeyoTheme.accent)
                        Text("多区锐度 + 曝光检测")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                }

                Spacer(minLength: 2)

                HStack(spacing: 2) {
                    ForEach(SmartFilterTab.allCases) { tab in
                        let isSelected = activeFilterTab == tab
                        let count = tab == .all ? modeScopedItems.count : (tab == .passed ? passedItems.count : rejectedItems.count)
                        Button {
                            activeFilterTab = tab
                            syncSelectionToDisplayed()
                        } label: {
                            Text("\(tab.label) \(count)")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(isSelected ? VeyoTheme.activePill : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            }

            if isAnalyzing && totalToAnalyze > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: Double(analyzedCount), total: Double(totalToAnalyze))
                        .tint(VeyoTheme.accent)
                    Text("\(analyzedCount)/\(totalToAnalyze)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.accent)
                }
            }
        }
    }

    private func toggleChip(icon: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isOn ? VeyoTheme.accent.opacity(0.9) : VeyoTheme.controlSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Registered Person Filter Strip

    private var personFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Button {
                    selectedPersonFilterID = nil
                    syncSelectionToDisplayed()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Text("全部人物")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selectedPersonFilterID == nil ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(selectedPersonFilterID == nil ? VeyoTheme.accent : VeyoTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                ForEach(registeredPersons) { person in
                    let isSelected = selectedPersonFilterID == person.id
                    let count = photoCount(forPersonID: person.id)
                    Button {
                        selectedPersonFilterID = isSelected ? nil : person.id
                        syncSelectionToDisplayed()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        HStack(spacing: 5) {
                            if let uiImg = UIImage(data: person.avatarJPEGData) {
                                Image(uiImage: uiImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 20, height: 20)
                                    .clipShape(Circle())
                            }
                            Text(person.name)
                                .font(.system(size: 11, weight: .bold))
                            Text("\(count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .opacity(0.8)
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                        .padding(.leading, 4)
                        .padding(.trailing, 9)
                        .padding(.vertical, 4)
                        .background(isSelected ? VeyoTheme.accent : VeyoTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func personQuickActionBar(person: RegisteredPersonProfile) -> some View {
        let personItems = modeScopedItems
        let personItemIDs = Set(personItems.map(\.id))
        let hasItems = !personItems.isEmpty
        let canPaste = viewModel.canPasteGrade(to: personItemIDs)
        let firstModelID = viewModel.aiGovernance.personalModels.first?.id

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Button {
                    guard let first = personItems.first else { return }
                    analysisTask?.cancel()
                    viewModel.applyPersonFilter(name: person.name, assetIDs: personItemIDs)
                    Task {
                        await viewModel.selectAndDevelop(item: first)
                        dismiss()
                    }
                } label: {
                    Label("仅修「\(person.name)」(\(personItems.count))", systemImage: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(hasItems ? VeyoTheme.onAccent : VeyoTheme.textMuted)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(hasItems ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!hasItems)

                Button {
                    guard hasItems else { return }
                    analysisTask?.cancel()
                    viewModel.applyPersonFilter(name: person.name, assetIDs: personItemIDs)
                    viewModel.activeTab = .mediaBin
                    dismiss()
                } label: {
                    Label("相册看 TA", systemImage: "photo.stack")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hasItems ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!hasItems)

                Menu {
                    Button {
                        viewModel.runBatchPersonalStyleRetouch(
                            itemIDs: personItemIDs,
                            modelID: firstModelID
                        )
                        showBanner("已对「\(person.name)」的 \(personItemIDs.count) 张照片发起批量 AI 修图")
                    } label: {
                        Label("批量 AI 风格修图 (\(personItemIDs.count) 张)", systemImage: "wand.and.stars")
                    }

                    Button {
                        viewModel.pasteGradeToMediaItems(personItemIDs)
                        showBanner("已将复制的调色粘贴到「\(person.name)」的 \(personItemIDs.count) 张照片")
                    } label: {
                        Label("粘贴调色到 TA (\(personItemIDs.count) 张)", systemImage: "doc.on.clipboard")
                    }
                    .disabled(!canPaste)

                    Divider()

                    Button {
                        viewModel.setRating(5, for: personItemIDs)
                        showBanner("已将「\(person.name)」的 \(personItemIDs.count) 张照片标为 5★")
                    } label: {
                        Label("全部标为 5★", systemImage: "star.fill")
                    }
                } label: {
                    Label("批量修 TA", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(hasItems ? VeyoTheme.accent : VeyoTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.65), lineWidth: 1))
                }
                .disabled(!hasItems)
            }
            .padding(.horizontal, 14)
        }
    }

    // MARK: - Hero Inspection Stage (Swipeable Card + Face Boxes + Leica 1:1 Face Crop Strip)

    private func heroInspectionStage(item: MediaBinItem) -> some View {
        let analysis = resultsByID[item.id]
        let dec = decision(for: item.id)
        let matches = faceMatchesByAsset[item.id] ?? [:]

        // Visual drag feedback for rapid culling
        let swipeStamp: (text: String, color: Color, progress: Double)? = {
            switch swipeMode {
            case .rapidCull:
                if dragOffset.width > 24 {
                    return ("保留 ✓", Color.green, min(1.0, Double(dragOffset.width - 24) / 70.0))
                } else if dragOffset.width < -24 {
                    return ("淘汰 ✕", Color.red, min(1.0, Double(-dragOffset.width - 24) / 70.0))
                }
                return nil
            case .browse:
                if dragOffset.height < -24 {
                    return ("保留 ✓", Color.green, min(1.0, Double(-dragOffset.height - 24) / 65.0))
                } else if dragOffset.height > 24 {
                    return ("淘汰 ✕", Color.red, min(1.0, Double(dragOffset.height - 24) / 65.0))
                }
                return nil
            }
        }()

        return VStack(spacing: 8) {
            // Main Swipeable Photo Canvas
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black)

                if let image = previewImages[item.id] ?? viewModel.thumbnails[item.id] {
                    GeometryReader { proxy in
                        let imgRect = aspectFitRect(imageSize: image.size, in: proxy.size)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: proxy.size.width, height: proxy.size.height)

                            if options.sceneMode != .landscape, let faces = analysis?.faces, !faces.isEmpty {
                                ForEach(faces) { face in
                                    let box = face.displayRect(in: imgRect)
                                    let ignored = options.ignoreBackgroundFaces && face.isBackgroundPasserby && faces.count > 1
                                    let passed = face.passes(under: options)
                                    let strokeColor: Color = ignored ? Color.gray : (passed ? Color.green : Color.red)
                                    let matchedName = matches[face.id]?.personName
                                    let tagText = matchedName != nil
                                        ? "\(matchedName!) \(Int(face.focusScore.rounded()))"
                                        : "#\(face.id) \(Int(face.focusScore.rounded()))"

                                    ZStack(alignment: .topLeading) {
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .stroke(strokeColor, style: StrokeStyle(lineWidth: ignored ? 1.0 : 1.8, dash: ignored ? [4, 3] : []))
                                            .frame(width: max(12, box.width), height: max(12, box.height))

                                        Text(tagText)
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(strokeColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                            .offset(y: -16)
                                    }
                                    .position(x: box.midX, y: box.midY)
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    ProgressView().tint(VeyoTheme.accent)
                }

                // Live swipe stamp overlay (保留 ✓ / 淘汰 ✕)
                if let stamp = swipeStamp {
                    Text(stamp.text)
                        .font(.title2.weight(.black))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(stamp.color.opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.7), lineWidth: 2)
                        )
                        .opacity(stamp.progress)
                        .scaleEffect(0.88 + stamp.progress * 0.16)
                        .allowsHitTesting(false)
                }

                // Top & Bottom HUD overlays
                VStack {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            if let dec {
                                HStack(spacing: 4) {
                                    Image(systemName: dec.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    Text(dec.passed ? "通过" : "淘汰")
                                    Text("·")
                                    Image(systemName: dec.sceneTag.iconName)
                                        .font(.system(size: 10, weight: .bold))
                                    Text(dec.sceneTag.label)
                                    Text("· \(Int(dec.headlineScore.rounded()))分")
                                        .monospacedDigit()
                                }
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background((dec.passed ? Color.green : Color.red).opacity(0.86), in: Capsule())
                            } else {
                                HStack(spacing: 5) {
                                    ProgressView().scaleEffect(0.65).tint(.white)
                                    Text("分析中…")
                                }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.65), in: Capsule())
                            }

                            Spacer()

                            // Swipe mode toggle pill
                            Button {
                                swipeMode = (swipeMode == .rapidCull) ? .browse : .rapidCull
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showBanner("\(swipeMode.title)：\(swipeMode.hint)")
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: swipeMode == .rapidCull ? "hand.draw" : "arrow.left.and.right")
                                    Text(swipeMode.title)
                                }
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.68), in: Capsule())
                                .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.6), lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task {
                                    analysisTask?.cancel()
                                    await viewModel.selectAndDevelop(item: item)
                                    dismiss()
                                }
                            } label: {
                                Label("调色", systemImage: "slider.horizontal.3")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.black.opacity(0.68), in: Capsule())
                                    .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.7))
                            }
                            .buttonStyle(.plain)
                        }

                        if let dec, !dec.secondaryTags.isEmpty {
                            HStack(spacing: 5) {
                                ForEach(dec.secondaryTags, id: \.self) { cue in
                                    Text(cue)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Color.black.opacity(0.58), in: Capsule())
                                        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
                                }
                            }
                        }
                    }
                    .padding(10)

                    Spacer()

                    // Left / Right quick step buttons on edges
                    HStack {
                        Button {
                            stepSelection(by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 30, height: 44)
                                .background(Color.black.opacity(0.42), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .opacity((currentIndex ?? 0) > 0 ? 1 : 0.25)

                        Spacer()

                        Button {
                            stepSelection(by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 30, height: 44)
                                .background(Color.black.opacity(0.42), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .opacity((currentIndex ?? 0) < displayedItems.count - 1 ? 1 : 0.25)
                    }
                    .padding(.horizontal, 8)

                    Spacer()

                    // Bottom Verdict & Quick Keep/Reject Bar
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            if let dec {
                                Text(dec.reason)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            Text(swipeMode.hint)
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }

                        Spacer()

                        HStack(spacing: 6) {
                            Button {
                                applyQuickDecision(for: item, keep: false, autoAdvance: true)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "xmark")
                                    Text("淘汰")
                                }
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background((dec?.passed == false ? Color.red : Color.white.opacity(0.18)), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                applyQuickDecision(for: item, keep: true, autoAdvance: true)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "checkmark")
                                    Text("保留")
                                }
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(dec?.passed == true ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background((dec?.passed == true ? Color.green : Color.white.opacity(0.18)), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.72))
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .offset(
                x: swipeMode == .rapidCull ? dragOffset.width : dragOffset.width * 0.45,
                y: swipeMode == .browse ? dragOffset.height * 0.45 : dragOffset.height * 0.12
            )
            .rotationEffect(.degrees(swipeMode == .rapidCull ? Double(dragOffset.width) / 28.0 : 0))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        swipeStamp?.color.opacity(0.85) ?? VeyoTheme.border,
                        lineWidth: swipeStamp != nil ? 2.0 : 1.0
                    )
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        dragOffset = value.translation
                    }
                    .onEnded { value in
                        handleSwipeEnded(value: value, for: item)
                    }
            )
            .task(id: item.id) {
                await ensurePreviewLoaded(for: item)
                prefetchNeighbors(around: item.id)
            }

            // Bottom Detail Panel: Leica 1:1 Face Crops (with tap-to-register) OR Landscape Metrics Strip
            if options.sceneMode == .landscape || (analysis != nil && analysis?.faces.isEmpty == true) {
                landscapeInspectionStrip(analysis: analysis)
            } else {
                faceCropInspectionStrip(item: item, analysis: analysis, matches: matches)
            }
        }
    }

    private func handleSwipeEnded(value: DragGesture.Value, for item: MediaBinItem) {
        let dx = value.translation.width
        let dy = value.translation.height
        let vx = value.predictedEndTranslation.width
        let vy = value.predictedEndTranslation.height

        switch swipeMode {
        case .rapidCull:
            if dx > 72 || vx > 190 {
                withAnimation(.easeOut(duration: 0.18)) {
                    dragOffset = CGSize(width: 360, height: 0)
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    dragOffset = .zero
                    applyQuickDecision(for: item, keep: true, autoAdvance: true)
                }
            } else if dx < -72 || vx < -190 {
                withAnimation(.easeOut(duration: 0.18)) {
                    dragOffset = CGSize(width: -360, height: 0)
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    dragOffset = .zero
                    applyQuickDecision(for: item, keep: false, autoAdvance: true)
                }
            } else {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                    dragOffset = .zero
                }
            }

        case .browse:
            if abs(dx) > abs(dy) {
                if dx < -55 || vx < -160 {
                    dragOffset = .zero
                    stepSelection(by: 1)
                } else if dx > 55 || vx > 160 {
                    dragOffset = .zero
                    stepSelection(by: -1)
                } else {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        dragOffset = .zero
                    }
                }
            } else {
                if dy < -65 || vy < -170 {
                    dragOffset = .zero
                    applyQuickDecision(for: item, keep: true, autoAdvance: true)
                } else if dy > 65 || vy > 170 {
                    dragOffset = .zero
                    applyQuickDecision(for: item, keep: false, autoAdvance: true)
                } else {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        dragOffset = .zero
                    }
                }
            }
        }
    }

    private func applyQuickDecision(for item: MediaBinItem, keep: Bool, autoAdvance: Bool) {
        let prev = manualOverrides[item.id]
        undoStack.append((id: item.id, previousOverride: prev))
        if undoStack.count > 40 {
            undoStack.removeFirst()
        }
        manualOverrides[item.id] = keep
        UIImpactFeedbackGenerator(style: keep ? .medium : .light).impactOccurred()

        if autoAdvance {
            // Advance to next photo cleanly
            if activeFilterTab == .all {
                stepSelection(by: 1)
            } else {
                // In passed/rejected tab, item may leave current list; keep index valid
                syncSelectionToDisplayed()
            }
        }
    }

    private func performUndo() {
        guard let last = undoStack.popLast() else { return }
        if let prev = last.previousOverride {
            manualOverrides[last.id] = prev
        } else {
            manualOverrides.removeValue(forKey: last.id)
        }
        selectedItemID = last.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showBanner("已撤回上一次筛选判定")
    }

    private func stepSelection(by delta: Int) {
        guard let idx = currentIndex else { return }
        let next = idx + delta
        guard displayedItems.indices.contains(next) else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        selectedItemID = displayedItems[next].id
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func syncSelectionToDisplayed() {
        if let id = selectedItemID, displayedItems.contains(where: { $0.id == id }) {
            return
        }
        selectedItemID = displayedItems.first?.id
    }

    // MARK: - Leica 1:1 Face Crop Strip (Tap Any Face to Register / Name)

    @ViewBuilder
    private func faceCropInspectionStrip(
        item: MediaBinItem,
        analysis: PhotoFocusAnalysisResult?,
        matches: [Int: FaceMatchResult]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("人脸 1:1 切片", systemImage: "face.smiling")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("点击人脸可注册/命名")
                    .font(.system(size: 10))
                    .foregroundStyle(VeyoTheme.accent)
                Spacer()
                if let analysis, !analysis.faces.isEmpty {
                    Text("共 \(analysis.faces.count) 张脸")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            if let faces = analysis?.faces, !faces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(faces) { face in
                            let ignored = options.ignoreBackgroundFaces && face.isBackgroundPasserby && faces.count > 1
                            let passed = face.passes(under: options)
                            let borderColor: Color = ignored ? VeyoTheme.border : (passed ? Color.green : Color.red)
                            let match = matches[face.id]

                            Button {
                                openFaceRegistration(assetID: item.id, face: face, existingMatch: match)
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        if let data = face.cropJPEGData, let uiImg = UIImage(data: data) {
                                            Image(uiImage: uiImg)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 78, height: 78)
                                                .clipped()
                                        } else {
                                            Rectangle()
                                                .fill(VeyoTheme.controlSurface)
                                                .frame(width: 78, height: 78)
                                                .overlay(Image(systemName: "person.fill").foregroundStyle(VeyoTheme.textMuted))
                                        }

                                        VStack {
                                            HStack {
                                                Spacer()
                                                let badgeLabel: String = {
                                                    guard let match else { return "#\(face.id)" }
                                                    if match.isUserConfirmed { return "✓ \(match.personName)" }
                                                    return match.distance < 0.43 ? match.personName : "? \(match.personName)"
                                                }()
                                                let badgeBG: Color = {
                                                    guard let match else { return Color.black.opacity(0.68) }
                                                    if match.isUserConfirmed { return Color.green }
                                                    return match.distance < 0.43 ? VeyoTheme.accent : VeyoTheme.warningAmber
                                                }()
                                                Text(badgeLabel)
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(match != nil ? Color.black : .white)
                                                    .lineLimit(1)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(badgeBG, in: Capsule())
                                            }
                                            Spacer()
                                            if match == nil {
                                                HStack(spacing: 2) {
                                                    Image(systemName: "person.badge.plus")
                                                        .font(.system(size: 8, weight: .bold))
                                                    Text("命名")
                                                        .font(.system(size: 8, weight: .bold))
                                                }
                                                .foregroundStyle(.white.opacity(0.92))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.black.opacity(0.62), in: Capsule())
                                            } else if match?.isUserConfirmed == false {
                                                Text("确认/纠错")
                                                    .font(.system(size: 8, weight: .bold))
                                                    .foregroundStyle(.white.opacity(0.92))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(Color.black.opacity(0.65), in: Capsule())
                                            }
                                        }
                                        .padding(4)
                                    }
                                    .frame(width: 78, height: 78)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(borderColor, lineWidth: 1.8)
                                    )

                                    HStack(spacing: 3) {
                                        Text("\(Int(face.focusScore.rounded()))分")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(ignored ? VeyoTheme.textMuted : (passed ? Color.green : Color.red))

                                        if ignored {
                                            Text("路人")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(VeyoTheme.textMuted)
                                        } else if options.checkClosedEyes && face.isEyesClosed {
                                            Text("闭眼")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(VeyoTheme.warningAmber)
                                        } else {
                                            Text(passed ? "合焦" : "跑焦")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(passed ? Color.green : Color.red)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "hourglass")
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text("正在扫描照片并提取人脸 1:1 切片…")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            }
        }
        .padding(10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - Landscape Sharpness & Exposure Strip

    @ViewBuilder
    private func landscapeInspectionStrip(analysis: PhotoFocusAnalysisResult?) -> some View {
        let rawTag = analysis?.detectedSceneTag ?? .scene
        let displayTag: PhotoSceneTag = (rawTag == .portrait || rawTag == .groupPortrait) ? .scene : rawTag
        let cues = analysis?.secondaryTags ?? []
        let shadowGoodThreshold = displayTag == .night ? 0.55 : 0.25

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("\(displayTag.label) · 锐度与曝光分析", systemImage: displayTag.iconName)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)

                ForEach(cues, id: \.self) { cue in
                    Text(cue)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                }

                Spacer()
                if let m = analysis?.landscapeMetrics {
                    Text("综合 \(Int(m.overallScore.rounded())) 分")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(VeyoTheme.accent)
                }
            }

            if let m = analysis?.landscapeMetrics {
                HStack(spacing: 8) {
                    metricPill(title: displayTag == .closeUp ? "主体锐度" : "多区锐度", value: "\(Int(m.scenicSharpnessScore.rounded()))分", good: m.scenicSharpnessScore >= options.intensity.landscapePassThreshold)
                    metricPill(title: "峰值区域", value: "\(Int(m.peakZoneSharpnessScore.rounded()))分", good: m.peakZoneSharpnessScore >= options.intensity.landscapePassThreshold)
                    metricPill(title: "高光过曝", value: "\(Int((m.highlightClipRatio * 100).rounded()))%", good: m.highlightClipRatio <= 0.18)
                    metricPill(title: "暗部死黑", value: "\(Int((m.shadowCrushRatio * 100).rounded()))%", good: m.shadowCrushRatio <= shadowGoodThreshold)
                }
            } else {
                Text("正在评估多区域锐度与曝光分布…")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.vertical, 6)
            }
        }
        .padding(10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private func metricPill(title: String, value: String, good: Bool) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(VeyoTheme.textSecondary)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(good ? Color.green : VeyoTheme.warningAmber)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Auto-Scrolling Bottom Filmstrip & Batch Actions

    private var photoFilmstripBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 7) {
                    ForEach(displayedItems) { item in
                        let isSelected = currentItem?.id == item.id
                        let dec = decision(for: item.id)
                        let faceCount = resultsByID[item.id]?.faces.count ?? 0

                        Button {
                            selectedItemID = item.id
                        } label: {
                            ZStack {
                                if let thumb = viewModel.thumbnails[item.id] ?? previewImages[item.id] {
                                    Image(uiImage: thumb)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    VeyoTheme.controlSurface
                                }
                            }
                            .frame(width: 58, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                if let dec {
                                    Image(systemName: dec.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(dec.passed ? Color.green : Color.red)
                                        .background(Color.black.opacity(0.7), in: Circle())
                                        .padding(3)
                                }
                            }
                            .overlay(alignment: .bottomLeading) {
                                if faceCount > 0 {
                                    Text("\(faceCount)脸")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.black.opacity(0.72), in: Capsule())
                                        .padding(3)
                                } else if let tag = resultsByID[item.id]?.detectedSceneTag {
                                    let safeTag: PhotoSceneTag = (tag == .portrait || tag == .groupPortrait) ? .scene : tag
                                    Text(safeTag.label)
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.black.opacity(0.72), in: Capsule())
                                        .padding(3)
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 2.2 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(height: 64)
            .onChange(of: selectedItemID) { _, newID in
                guard let newID else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private var bottomBatchActionBar: some View {
        HStack(spacing: 10) {
            Button {
                let ids = Set(passedItems.map(\.id))
                guard !ids.isEmpty else { return }
                viewModel.setRating(5, for: ids)
                showBanner("已将 \(ids.count) 张通过照片标为 5★，可在素材页按星级筛选")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill")
                        .foregroundStyle(VeyoTheme.ratingStar)
                    Text("通过标 5★ (\(passedItems.count))")
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(passedItems.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(passedItems.isEmpty || isPerformingBatchAction)

            Button {
                isShowingRemoveDialog = true
            } label: {
                HStack(spacing: 5) {
                    if isPerformingBatchAction {
                        ProgressView().scaleEffect(0.8).tint(.white)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text("移除淘汰 (\(rejectedItems.count))")
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(rejectedItems.isEmpty ? VeyoTheme.textMuted : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    rejectedItems.isEmpty ? VeyoTheme.destructive.opacity(0.28) : VeyoTheme.destructive,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(rejectedItems.isEmpty || isPerformingBatchAction)
        }
    }

    // MARK: - Empty States

    private var emptyPhotosView: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.rectangle.badge.plus")
                .font(.system(size: 38))
                .foregroundStyle(VeyoTheme.textMuted)
            Text("当前相册暂无可筛选的照片")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("请先导入 CR3 / DNG / HEIC / JPG 照片后再使用智能选片。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .padding(24)
    }

    private var emptyFilteredTabView: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 34))
                .foregroundStyle(VeyoTheme.textMuted)
            Text(selectedPersonFilterID != nil ? "该人物在当前分组下暂无照片" : "当前模式/分组暂无符合条件的照片")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)
            HStack(spacing: 10) {
                if selectedPersonFilterID != nil {
                    Button("显示全部人物") {
                        selectedPersonFilterID = nil
                        syncSelectionToDisplayed()
                    }
                    .buttonStyle(.bordered)
                    .tint(VeyoTheme.accent)
                }
                if activeFilterTab != .all {
                    Button("查看全部") {
                        activeFilterTab = .all
                        syncSelectionToDisplayed()
                    }
                    .buttonStyle(.bordered)
                    .tint(VeyoTheme.accent)
                }
            }
        }
    }

    // MARK: - Face Registration & Matching

    private func openFaceRegistration(assetID: UUID, face: DetectedFaceFocusResult, existingMatch: FaceMatchResult?) {
        let allResults = Array(resultsByID.values)
        let similarCount = FaceIdentityMatcher.countSimilarFaces(to: face, in: allResults)
        registrationTarget = FaceRegistrationTarget(
            assetID: assetID,
            face: face,
            existingMatch: existingMatch,
            similarPhotoCount: similarCount
        )
    }

    private func confirmFaceMatch(assetID: UUID, face: DetectedFaceFocusResult, personID: UUID) {
        guard let idx = registeredPersons.firstIndex(where: { $0.id == personID }) else { return }
        let key = FaceIdentityMatcher.faceKey(assetID: assetID, faceID: face.id)
        for pIdx in registeredPersons.indices where pIdx != idx {
            registeredPersons[pIdx].confirmedFaceKeys.remove(key)
        }
        registeredPersons[idx].rejectedFaceKeys.remove(key)
        registeredPersons[idx].confirmedFaceKeys.insert(key)
        if let fp = face.featurePrintData,
           !registeredPersons[idx].featurePrints.contains(fp),
           registeredPersons[idx].featurePrints.count < 12 {
            registeredPersons[idx].featurePrints.append(fp)
        }
        RegisteredPersonStore.save(registeredPersons)
        recomputeAllFaceMatches()
        showBanner("已确认是「\(registeredPersons[idx].name)」，已加强该人物识别特征")
    }

    private func rejectFaceMatch(assetID: UUID, face: DetectedFaceFocusResult, personID: UUID) {
        guard let idx = registeredPersons.firstIndex(where: { $0.id == personID }) else { return }
        let key = FaceIdentityMatcher.faceKey(assetID: assetID, faceID: face.id)
        registeredPersons[idx].confirmedFaceKeys.remove(key)
        registeredPersons[idx].rejectedFaceKeys.insert(key)
        if let fp = face.featurePrintData,
           !registeredPersons[idx].negativeFeaturePrints.contains(fp) {
            if registeredPersons[idx].negativeFeaturePrints.count >= 16 {
                registeredPersons[idx].negativeFeaturePrints.removeFirst()
            }
            registeredPersons[idx].negativeFeaturePrints.append(fp)
        }
        RegisteredPersonStore.save(registeredPersons)
        recomputeAllFaceMatches()
        showBanner("已标记不是「\(registeredPersons[idx].name)」，后续将避免误判")
    }

    private func registerNewPerson(
        name: String,
        from face: DetectedFaceFocusResult,
        assetID: UUID,
        rejectingFalseMatchPersonID: UUID? = nil
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let fp = face.featurePrintData else { return }
        let key = FaceIdentityMatcher.faceKey(assetID: assetID, faceID: face.id)

        // If this face was falsely matched to an existing person, record negative exclusion on that person without touching their profile.
        if let wrongID = rejectingFalseMatchPersonID,
           let wrongIdx = registeredPersons.firstIndex(where: { $0.id == wrongID }) {
            registeredPersons[wrongIdx].confirmedFaceKeys.remove(key)
            registeredPersons[wrongIdx].rejectedFaceKeys.insert(key)
            if !registeredPersons[wrongIdx].negativeFeaturePrints.contains(fp) {
                if registeredPersons[wrongIdx].negativeFeaturePrints.count >= 16 {
                    registeredPersons[wrongIdx].negativeFeaturePrints.removeFirst()
                }
                registeredPersons[wrongIdx].negativeFeaturePrints.append(fp)
            }
        }

        let avatar = face.cropJPEGData ?? Data()
        let profile = RegisteredPersonProfile(
            name: trimmed,
            avatarJPEGData: avatar,
            featurePrints: [fp],
            confirmedFaceKeys: [key]
        )
        registeredPersons.append(profile)
        RegisteredPersonStore.save(registeredPersons)
        recomputeAllFaceMatches()
        let matchedPhotos = photoCount(forPersonID: profile.id)
        showBanner("已注册新人物「\(trimmed)」，同批共匹配 \(matchedPhotos) 张照片")
    }

    private func attachFace(
        _ face: DetectedFaceFocusResult,
        assetID: UUID,
        toPersonID personID: UUID,
        rejectingPreviousPersonID: UUID? = nil
    ) {
        guard let idx = registeredPersons.firstIndex(where: { $0.id == personID }) else { return }
        let key = FaceIdentityMatcher.faceKey(assetID: assetID, faceID: face.id)

        if let prevID = rejectingPreviousPersonID, prevID != personID,
           let prevIdx = registeredPersons.firstIndex(where: { $0.id == prevID }) {
            registeredPersons[prevIdx].confirmedFaceKeys.remove(key)
            registeredPersons[prevIdx].rejectedFaceKeys.insert(key)
            if let fp = face.featurePrintData, !registeredPersons[prevIdx].negativeFeaturePrints.contains(fp) {
                if registeredPersons[prevIdx].negativeFeaturePrints.count >= 16 {
                    registeredPersons[prevIdx].negativeFeaturePrints.removeFirst()
                }
                registeredPersons[prevIdx].negativeFeaturePrints.append(fp)
            }
        }

        for pIdx in registeredPersons.indices where pIdx != idx {
            registeredPersons[pIdx].confirmedFaceKeys.remove(key)
        }
        registeredPersons[idx].rejectedFaceKeys.remove(key)
        registeredPersons[idx].confirmedFaceKeys.insert(key)
        if let fp = face.featurePrintData,
           !registeredPersons[idx].featurePrints.contains(fp),
           registeredPersons[idx].featurePrints.count < 12 {
            registeredPersons[idx].featurePrints.append(fp)
        }
        RegisteredPersonStore.save(registeredPersons)
        recomputeAllFaceMatches()
        let name = registeredPersons[idx].name
        showBanner("已归类到「\(name)」，识别准确度已增强")
    }

    private func renamePerson(personID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = registeredPersons.firstIndex(where: { $0.id == personID }) else { return }
        registeredPersons[idx].name = trimmed
        RegisteredPersonStore.save(registeredPersons)
        recomputeAllFaceMatches()
        showBanner("已更名为「\(trimmed)」")
    }

    private func deletePerson(personID: UUID) {
        registeredPersons.removeAll(where: { $0.id == personID })
        if selectedPersonFilterID == personID {
            selectedPersonFilterID = nil
        }
        RegisteredPersonStore.save(registeredPersons)
        recomputeAllFaceMatches()
        syncSelectionToDisplayed()
    }

    private func recomputeAllFaceMatches() {
        let profiles = registeredPersons
        guard !profiles.isEmpty else {
            faceMatchesByAsset.removeAll()
            return
        }
        var updated: [UUID: [Int: FaceMatchResult]] = [:]
        for (assetID, result) in resultsByID {
            var perFace: [Int: FaceMatchResult] = [:]
            for face in result.faces {
                if let match = FaceIdentityMatcher.bestMatch(for: face, assetID: assetID, in: profiles) {
                    perFace[face.id] = match
                }
            }
            if !perFace.isEmpty {
                updated[assetID] = perFace
            }
        }
        faceMatchesByAsset = updated
    }

    private func matchFaces(for result: PhotoFocusAnalysisResult) {
        guard !registeredPersons.isEmpty, !result.faces.isEmpty else { return }
        var perFace: [Int: FaceMatchResult] = [:]
        for face in result.faces {
            if let match = FaceIdentityMatcher.bestMatch(for: face, assetID: result.assetID, in: registeredPersons) {
                perFace[face.id] = match
            }
        }
        if !perFace.isEmpty {
            faceMatchesByAsset[result.assetID] = perFace
        }
    }

    // MARK: - Background Culling Pipeline

    private func startAnalysis(forceAll: Bool) {
        analysisTask?.cancel()
        let targets = forceAll ? photoItems : photoItems.filter { resultsByID[$0.id] == nil }
        guard !targets.isEmpty else { return }

        if forceAll {
            resultsByID.removeAll()
            manualOverrides.removeAll()
            faceMatchesByAsset.removeAll()
            undoStack.removeAll()
        }

        isAnalyzing = true
        analyzedCount = 0
        totalToAnalyze = targets.count

        let jobs = targets.map { item in
            PhotoCullingJob(id: item.id, url: item.url, photoLocalIdentifier: item.photoLocalIdentifier)
        }

        analysisTask = Task {
            let engine = PhotoFocusCullingEngine()
            let maxConcurrency = 3
            var nextIndex = 0

            await withTaskGroup(of: PhotoFocusAnalysisResult?.self) { group in
                func enqueueNext() {
                    guard nextIndex < jobs.count else { return }
                    let job = jobs[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        guard !Task.isCancelled else { return nil }
                        guard let cg = await Self.loadAnalysisCGImage(for: job, maxPixelSize: 2048) else {
                            return nil
                        }
                        guard !Task.isCancelled else { return nil }
                        return engine.analyze(cgImage: cg, assetID: job.id)
                    }
                }

                for _ in 0..<min(maxConcurrency, jobs.count) {
                    enqueueNext()
                }

                for await maybeResult in group {
                    if Task.isCancelled { break }
                    if let res = maybeResult {
                        await MainActor.run {
                            resultsByID[res.assetID] = res
                            matchFaces(for: res)
                            analyzedCount += 1
                        }
                    } else {
                        await MainActor.run {
                            analyzedCount += 1
                        }
                    }
                    enqueueNext()
                }
            }

            await MainActor.run {
                isAnalyzing = false
                syncSelectionToDisplayed()
            }
        }
    }

    private func removeRejected(deleteOriginals: Bool) {
        let ids = Set(rejectedItems.map(\.id))
        guard !ids.isEmpty else { return }
        isPerformingBatchAction = true
        Task {
            await viewModel.removeItemsFromProject(ids: ids, deleteOriginalFiles: deleteOriginals)
            for id in ids {
                resultsByID.removeValue(forKey: id)
                manualOverrides.removeValue(forKey: id)
                previewImages.removeValue(forKey: id)
                faceMatchesByAsset.removeValue(forKey: id)
            }
            syncSelectionToDisplayed()
            isPerformingBatchAction = false
            showBanner("已移除 \(ids.count) 张未通过照片")
        }
    }

    private func ensurePreviewLoaded(for item: MediaBinItem) async {
        if previewImages[item.id] != nil { return }
        let job = PhotoCullingJob(id: item.id, url: item.url, photoLocalIdentifier: item.photoLocalIdentifier)
        if let cg = await Self.loadAnalysisCGImage(for: job, maxPixelSize: 1600) {
            previewImages[item.id] = UIImage(cgImage: cg)
        }
    }

    private func prefetchNeighbors(around id: UUID) {
        guard let idx = displayedItems.firstIndex(where: { $0.id == id }) else { return }
        let neighborIndices = [idx + 1, idx + 2, idx - 1].filter { displayedItems.indices.contains($0) }
        for nIdx in neighborIndices {
            let neighbor = displayedItems[nIdx]
            if previewImages[neighbor.id] == nil {
                Task {
                    await ensurePreviewLoaded(for: neighbor)
                }
            }
        }
    }

    private func showBanner(_ text: String) {
        statusBanner = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if statusBanner == text {
                statusBanner = nil
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let imgAspect = imageSize.width / imageSize.height
        let containerAspect = containerSize.width / containerSize.height
        let drawSize: CGSize
        if containerAspect > imgAspect {
            let h = containerSize.height
            drawSize = CGSize(width: h * imgAspect, height: h)
        } else {
            let w = containerSize.width
            drawSize = CGSize(width: w, height: w / imgAspect)
        }
        return CGRect(
            x: (containerSize.width - drawSize.width) * 0.5,
            y: (containerSize.height - drawSize.height) * 0.5,
            width: drawSize.width,
            height: drawSize.height
        )
    }

    // MARK: - High-Speed Image Loader

    private struct PhotoCullingJob: Sendable {
        let id: UUID
        let url: URL
        let photoLocalIdentifier: String?
    }

    private static func loadAnalysisCGImage(for job: PhotoCullingJob, maxPixelSize: Int) async -> CGImage? {
        if let localID = job.photoLocalIdentifier, !localID.isEmpty {
            if let phCG = await loadCGImageFromPhotos(localIdentifier: localID, maxPixelSize: maxPixelSize) {
                return phCG
            }
        }

        let didAccess = job.url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { job.url.stopAccessingSecurityScopedResource() }
        }

        guard let source = CGImageSourceCreateWithURL(job.url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func loadCGImageFromPhotos(localIdentifier: String, maxPixelSize: Int) async -> CGImage? {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetched.firstObject else { return nil }

        return await withCheckedContinuation { continuation in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            opts.isSynchronous = false

            let target = CGSize(width: maxPixelSize, height: maxPixelSize)
            let resumed = CullingLockedOnce()
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: target,
                contentMode: .aspectFit,
                options: opts
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }
                if resumed.trySet() {
                    continuation.resume(returning: image?.cgImage)
                }
            }
        }
    }
}

// MARK: - Face Registration & Naming Sheet

private struct FaceRegistrationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: FaceRegistrationTarget
    let registeredPersons: [RegisteredPersonProfile]
    let onConfirmMatch: (UUID) -> Void
    let onRejectMatch: (UUID) -> Void
    let onRegisterNew: (String) -> Void
    let onAttachToExisting: (UUID) -> Void
    let onRenameExisting: (UUID, String) -> Void
    let onDeleteExisting: (UUID) -> Void

    @State private var newPersonName: String = ""
    @State private var renameInput: String = ""
    @State private var isManageExpanded: Bool = false

    private var otherRegisteredPersons: [RegisteredPersonProfile] {
        guard let matchedID = target.existingMatch?.personID else {
            return registeredPersons
        }
        return registeredPersons.filter { $0.id != matchedID }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Enlarged 1:1 Face Crop Preview
                    HStack(spacing: 14) {
                        if let data = target.face.cropJPEGData, let uiImg = UIImage(data: data) {
                            Image(uiImage: uiImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 92, height: 92)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(VeyoTheme.accent, lineWidth: 1.5)
                                )
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            if let existing = target.existingMatch {
                                HStack(spacing: 6) {
                                    Text("识别为：\(existing.personName)")
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(VeyoTheme.accent)
                                    Text(existing.confidenceLabel)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(existing.isUserConfirmed ? Color.black : Color.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            existing.isUserConfirmed ? Color.green : (existing.distance < 0.43 ? VeyoTheme.accent : VeyoTheme.warningAmber),
                                            in: Capsule()
                                        )
                                }
                            } else {
                                Text("未识别人物")
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                            }

                            Text("对焦评分：\(Int(target.face.focusScore.rounded())) 分")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(VeyoTheme.textSecondary)

                            if target.similarPhotoCount > 1 {
                                Label("同批次检测到约 \(target.similarPhotoCount) 张疑似同一人", systemImage: "person.2.wave.2")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // Explicit Human-in-the-Loop Feedback when AI proposed a match
                    if let existing = target.existingMatch {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("标记是否正确？反馈将立即优化本批识别")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(VeyoTheme.textSecondary)

                            HStack(spacing: 10) {
                                Button {
                                    onConfirmMatch(existing.personID)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "checkmark.circle.fill")
                                        Text(existing.isUserConfirmed ? "已确认是 TA" : "是「\(existing.personName)」")
                                            .lineLimit(1)
                                    }
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.black)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(Color.green, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onRejectMatch(existing.personID)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "xmark.circle.fill")
                                        Text("不是 TA")
                                            .lineLimit(1)
                                    }
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(VeyoTheme.destructive, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Always-available Register as NEW Person section (NEVER overwrites Person 1)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(target.existingMatch != nil ? "直接注册为新人物（不会覆盖原人物）" : "注册为新人物（方便按人快筛与修图）")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textSecondary)

                        TextField("输入新人物名字，如：小美、阿伟、新娘…", text: $newPersonName)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))

                        let cleanNewName = newPersonName.trimmingCharacters(in: .whitespacesAndNewlines)
                        Button {
                            guard !cleanNewName.isEmpty else { return }
                            onRegisterNew(cleanNewName)
                            dismiss()
                        } label: {
                            Text("注册为新人物并自动匹配整批照片")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(cleanNewName.isEmpty ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(
                                    cleanNewName.isEmpty ? VeyoTheme.controlSurface : VeyoTheme.accent,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(cleanNewName.isEmpty)

                        if let existing = target.existingMatch {
                            Text("提交后会自动把此脸从「\(existing.personName)」中排除，防止再次误判。")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                    }

                    // Assign / Reassign to another existing registered person
                    if !otherRegisteredPersons.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(target.existingMatch != nil ? "或改归类到其他已注册人物" : "或归类到已有注册人物（追加多角度特征）")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(VeyoTheme.textSecondary)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                                ForEach(otherRegisteredPersons) { person in
                                    Button {
                                        onAttachToExisting(person.id)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 6) {
                                            if let uiImg = UIImage(data: person.avatarJPEGData) {
                                                Image(uiImage: uiImg)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 26, height: 26)
                                                    .clipShape(Circle())
                                            }
                                            Text(person.name)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(VeyoTheme.textPrimary)
                                                .lineLimit(1)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(7)
                                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Secondary collapsible section for renaming / deleting the matched person (prevents accidental overwrite)
                    if let existing = target.existingMatch {
                        DisclosureGroup(isExpanded: $isManageExpanded) {
                            VStack(spacing: 10) {
                                HStack(spacing: 8) {
                                    TextField("输入新名字", text: $renameInput)
                                        .textFieldStyle(.plain)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 9)
                                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                                    let cleanRename = renameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    Button("改名") {
                                        guard !cleanRename.isEmpty else { return }
                                        onRenameExisting(existing.personID, cleanRename)
                                        dismiss()
                                    }
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(cleanRename.isEmpty ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(cleanRename.isEmpty ? VeyoTheme.controlSurface : VeyoTheme.accent, in: Capsule())
                                    .buttonStyle(.plain)
                                    .disabled(cleanRename.isEmpty)
                                }

                                Button(role: .destructive) {
                                    onDeleteExisting(existing.personID)
                                    dismiss()
                                } label: {
                                    Label("从人物库删除「\(existing.personName)」", systemImage: "trash")
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                }
                            }
                            .padding(.top, 8)
                        } label: {
                            Text("管理「\(existing.personName)」档案（改名 / 删除）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                        .padding(12)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(16)
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("人物识别与纠错")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                newPersonName = ""
                renameInput = target.existingMatch?.personName ?? ""
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Registered Person Library Manager Sheet

private struct RegisteredPersonManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let persons: [RegisteredPersonProfile]
    let photoCountProvider: (UUID) -> Int
    let onRename: (UUID, String) -> Void
    let onDelete: (UUID) -> Void
    let onFilterByPerson: (UUID) -> Void

    @State private var editingPerson: RegisteredPersonProfile?
    @State private var draftName: String = ""

    var body: some View {
        NavigationStack {
            Group {
                if persons.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 36))
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text("还没有已注册的人物")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("在选片页面点击底部「人脸 1:1 切片」中的任意人脸，即可注册并设置人名。")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                } else {
                    List {
                        ForEach(persons) { person in
                            let count = photoCountProvider(person.id)
                            HStack(spacing: 12) {
                                if let uiImg = UIImage(data: person.avatarJPEGData) {
                                    Image(uiImage: uiImg)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 44, height: 44)
                                        .clipShape(Circle())
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.name)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                    Text("当前批次匹配 \(count) 张 · 样本 \(person.featurePrints.count) 个")
                                        .font(.caption2)
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                }
                                Spacer()
                                Button("只看Ta") {
                                    onFilterByPerson(person.id)
                                }
                                .font(.caption.weight(.bold))
                                .buttonStyle(.borderedProminent)
                                .tint(VeyoTheme.accent)
                            }
                            .listRowBackground(VeyoTheme.surface)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    onDelete(person.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button {
                                    editingPerson = person
                                    draftName = person.name
                                } label: {
                                    Label("改名", systemImage: "pencil")
                                }
                                .tint(.orange)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("已注册人物库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("修改人名", isPresented: Binding(
                get: { editingPerson != nil },
                set: { if !$0 { editingPerson = nil } }
            )) {
                TextField("输入新名字", text: $draftName)
                Button("取消", role: .cancel) { editingPerson = nil }
                Button("保存") {
                    if let p = editingPerson {
                        onRename(p.id, draftName)
                    }
                    editingPerson = nil
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private final class CullingLockedOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
