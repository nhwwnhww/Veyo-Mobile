import PhotosUI
import SwiftUI
import VeyoMobileCore

/// Smart Templates gallery inside the Home "灵感" tab, supporting video & photo-reel templates
/// with one-tap batch Photos selection and automatic Workspace timeline assembly.
struct SmartTemplatesView: View {
    @Bindable var viewModel: DarkroomViewModel

    private let filterOptions = ["全部", "旅拍", "照片快闪", "人像", "Vlog"]
    @State private var selectedFilter: String = "全部"
    @State private var activeTemplate: VeyoSmartTemplate? = nil

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var filteredTemplates: [VeyoSmartTemplate] {
        let all = viewModel.allSmartTemplates
        guard selectedFilter != "全部" else { return all }
        return all.filter { $0.category == selectedFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Category filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(filterOptions, id: \.self) { option in
                            let isSelected = selectedFilter == option
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedFilter = option
                                }
                            } label: {
                                Text(option)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? VeyoTheme.accent : VeyoTheme.surface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // 2-column template cards
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filteredTemplates) { template in
                        Button {
                            activeTemplate = template
                        } label: {
                            SmartTemplateCard(template: template)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                Text("选择模板后批量导入对应数量的视频或照片，微影将自动裁切节奏、挂载转场与配乐并直接打开时间线。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textMuted)
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .sheet(item: $activeTemplate) { template in
            SmartTemplateApplySheet(viewModel: viewModel, template: template)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct SmartTemplateCard: View {
    let template: VeyoSmartTemplate

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Visual cover banner
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [
                        Color(hex: template.accentHex).opacity(0.65),
                        Color(hex: template.secondaryHex)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 108)

                // Subtle timeline bar preview motif
                VStack {
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(template.slots) { slot in
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.white.opacity(0.32))
                                .frame(height: 7)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }

                HStack {
                    Text(template.mediaSummaryLabel)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.45), in: Capsule())

                    Spacer()

                    Image(systemName: template.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(10)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(template.title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)

                Text(template.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Label("\(template.slotCount) 镜", systemImage: "film")
                    Text("·")
                    Text(String(format: "%.1fs", template.totalDurationSeconds))
                        .monospacedDigit()
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(hex: template.accentHex))
                .padding(.top, 2)
            }
            .padding(11)
        }
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}

/// Detail & 1-tap apply sheet for a Smart Template:
/// Music-First flow with strictly on-demand beat detection, dynamic storyboard generation, and ordered PhotosPicker.
private struct SmartTemplateApplySheet: View {
    @Bindable var viewModel: DarkroomViewModel
    let template: VeyoSmartTemplate
    @Environment(\.dismiss) private var dismiss

    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var selectedMusicID: UUID? = nil

    // Strictly on-demand Beat-Sync state (only analyzes when toggle is enabled)
    @State private var beatSyncEnabled: Bool = false
    @State private var isAnalyzingBeats: Bool = false
    @State private var beatAnalysisError: String? = nil
    @State private var beatAnalysisCache: [UUID: WorkspaceAudioBeatAnalysis] = [:]
    @State private var beatAnalysisTask: Task<Void, Never>? = nil
    @State private var beatSyncConfig: WorkspaceBeatSyncConfig = .default
    @State private var audioEntrySeconds: Double = 0
    @State private var targetDurationSeconds: Double = 15

    private let targetDurationOptions: [Double] = [10, 15, 20, 30]

    private var pickerFilter: PHPickerFilter {
        if template.isPhotoOnly { return .images }
        if template.isVideoOnly { return .videos }
        return .any(of: [.videos, .images])
    }

    private var selectedMusicItem: LocalMusicLibraryItem? {
        guard let id = selectedMusicID else { return nil }
        return viewModel.musicLibrary.items.first(where: { $0.id == id })
    }

    private var activeBeatAnalysis: WorkspaceAudioBeatAnalysis? {
        guard beatSyncEnabled, let id = selectedMusicID else { return nil }
        return beatAnalysisCache[id]
    }

    private var dynamicPlan: DynamicBeatTemplatePlan? {
        guard beatSyncEnabled, let analysis = activeBeatAnalysis, let music = selectedMusicItem else { return nil }
        let availableFromEntry = max(3.0, music.durationSeconds - audioEntrySeconds)
        let effectiveTarget = min(targetDurationSeconds, availableFromEntry)
        return analysis.generateDynamicTemplatePlan(
            baseTemplate: template,
            entrySeconds: audioEntrySeconds,
            targetDurationSeconds: effectiveTarget,
            config: beatSyncConfig
        )
    }

    private var effectiveSlots: [SmartTemplateSlot] {
        dynamicPlan?.slots ?? template.slots
    }

    private var effectiveClimaxIndices: Set<Int> {
        dynamicPlan?.climaxSlotIndices ?? []
    }

    private var effectiveTotalDuration: Double {
        effectiveSlots.reduce(0) { $0 + $1.durationSeconds }
    }

    private var isBeatDrivenActive: Bool {
        beatSyncEnabled && activeBeatAnalysis != nil && selectedMusicItem != nil
    }

    private var selectedClimaxTransitionName: String {
        WorkspaceBeatSyncConfig.climaxTransitionChoices
            .first(where: { $0.id == beatSyncConfig.climaxTransitionEffectID })?.name ?? "高潮转场"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summaryHeaderCard

                        // Step 1: Music-First selection & on-demand Beat-Sync controls
                        musicAndBeatSection

                        // Step 2: Storyboard preview (auto-updated when Beat-Sync is enabled)
                        storyboardPreviewSection
                    }
                    .padding(16)
                }

                // Bottom primary CTA
                VStack(spacing: 8) {
                    if viewModel.isApplyingSmartTemplate {
                        HStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text(isBeatDrivenActive ? "正在按音乐节拍装配卡点工程…" : "正在自动装配时间线工程…")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    } else if isAnalyzingBeats {
                        HStack(spacing: 8) {
                            ProgressView().tint(.teal)
                            Text("正在识别音乐节拍与高潮点…")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                    } else {
                        let slotCountSnapshot = effectiveSlots.count
                        let isBeatDrivenSnapshot = isBeatDrivenActive
                        let isPhotoOnlySnapshot = template.isPhotoOnly
                        let isVideoOnlySnapshot = template.isVideoOnly
                        let accentHexSnapshot = template.accentHex
                        PhotosPicker(
                            selection: $pickedItems,
                            maxSelectionCount: slotCountSnapshot,
                            selectionBehavior: .ordered,
                            matching: pickerFilter,
                            photoLibrary: .shared()
                        ) {
                            SmartTemplateApplyButtonLabel(
                                slotCount: slotCountSnapshot,
                                isPhotoOnly: isPhotoOnlySnapshot,
                                isVideoOnly: isVideoOnlySnapshot,
                                accentHex: accentHexSnapshot,
                                isBeatDriven: isBeatDrivenSnapshot
                            )
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(white: 0.08))
            }
            .background(Color(white: 0.08).ignoresSafeArea())
            .navigationTitle("模板详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .onAppear {
                beatSyncConfig = viewModel.workspaceBeatSyncConfig
                if beatSyncConfig.mode == .markersOnly {
                    beatSyncConfig.mode = .everyNBeats
                }
                if selectedMusicID == nil, let recCat = template.recommendedMusicCategory {
                    selectedMusicID = viewModel.musicLibrary.items.first(where: { $0.category == recCat })?.id
                        ?? viewModel.musicLibrary.items.first?.id
                }
            }
            .onDisappear {
                beatAnalysisTask?.cancel()
                beatAnalysisTask = nil
            }
            .onChange(of: beatSyncEnabled) { _, enabled in
                if enabled {
                    triggerOnDemandBeatAnalysisIfNeeded()
                } else {
                    beatAnalysisTask?.cancel()
                    isAnalyzingBeats = false
                    beatAnalysisError = nil
                }
            }
            .onChange(of: selectedMusicID) { _, newID in
                audioEntrySeconds = 0
                beatAnalysisError = nil
                if newID == nil {
                    beatSyncEnabled = false
                    beatAnalysisTask?.cancel()
                    isAnalyzingBeats = false
                } else if beatSyncEnabled {
                    triggerOnDemandBeatAnalysisIfNeeded()
                }
            }
            .onChange(of: pickedItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let chosen = newItems
                let music = selectedMusicItem
                let useBeat = isBeatDrivenActive
                let slotsSnapshot = effectiveSlots
                let analysisSnapshot = activeBeatAnalysis
                let entrySnapshot = audioEntrySeconds
                let configSnapshot = beatSyncConfig
                let climaxSnapshot = effectiveClimaxIndices
                Task { @MainActor in
                    pickedItems = []
                    let success = await viewModel.applySmartTemplate(
                        template,
                        pickedItems: chosen,
                        selectedMusicItem: music,
                        customSlots: useBeat ? slotsSnapshot : nil,
                        beatAnalysis: useBeat ? analysisSnapshot : nil,
                        audioEntrySeconds: useBeat ? entrySnapshot : 0,
                        beatSyncConfig: useBeat ? configSnapshot : nil,
                        climaxSlotIndices: useBeat ? climaxSnapshot : []
                    )
                    if success {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Subviews

    private var summaryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: template.symbolName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(hex: template.accentHex))
                Text(template.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
            }

            Text(template.subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                templateMetaPill(icon: "film", text: "\(effectiveSlots.count) 个分镜")
                templateMetaPill(icon: "clock", text: String(format: "约 %.1f 秒", effectiveTotalDuration))
                if let analysis = activeBeatAnalysis {
                    templateMetaPill(
                        icon: "metronome.fill",
                        text: "\(Int(analysis.bpm.rounded())) BPM",
                        highlighted: true
                    )
                } else {
                    templateMetaPill(
                        icon: template.muteOriginalAudio ? "speaker.slash" : "speaker.wave.2",
                        text: template.muteOriginalAudio ? "默认原声关" : "保留原声"
                    )
                }
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var musicAndBeatSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("1. 先选配乐（支持按节拍自动生成分镜）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedMusicID != nil {
                    Text("含淡入淡出")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.teal)
                }
            }

            if viewModel.musicLibrary.items.isEmpty {
                Text("本地音乐库暂无曲目；可在工作区音乐库导入歌曲，或直接先套用固定模板。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            selectedMusicID = nil
                        } label: {
                            Text("暂不配乐")
                                .font(.system(size: 12, weight: selectedMusicID == nil ? .semibold : .medium))
                                .foregroundStyle(selectedMusicID == nil ? .black : .white.opacity(0.8))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(selectedMusicID == nil ? Color.white : Color.white.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(viewModel.musicLibrary.items) { music in
                            let active = selectedMusicID == music.id
                            Button {
                                selectedMusicID = music.id
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "music.note")
                                        .font(.system(size: 10))
                                    Text(music.title)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(active ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(active ? Color.teal : Color.white.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Strictly On-Demand Beat-Sync Toggle & Controls
                if let music = selectedMusicItem {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Image(systemName: "metronome.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.teal)
                                    Text("开启音乐节拍卡点")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                                Text("开启后才识别节拍点，并按歌曲节奏自动算出需要选几个素材")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $beatSyncEnabled)
                                .labelsHidden()
                                .tint(.teal)
                        }

                        if beatSyncEnabled {
                            if isAnalyzingBeats {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small).tint(.teal)
                                    Text("正在本地识别《\(music.title)》的节拍与高潮点…")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 4)
                            } else if let error = beatAnalysisError {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    Text(error)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                    Spacer()
                                    Button("重试") {
                                        triggerOnDemandBeatAnalysisIfNeeded(force: true)
                                    }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.teal)
                                }
                            } else if let analysis = activeBeatAnalysis {
                                beatControlsPanel(analysis: analysis, music: music)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(beatSyncEnabled ? Color.teal.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
    }

    private func beatControlsPanel(analysis: WorkspaceAudioBeatAnalysis, music: LocalMusicLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Color.white.opacity(0.1))

            // 1. Strategy selector
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("卡点策略")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(analysis.bpm.rounded())) BPM · \(analysis.beatCount) 拍 · \(analysis.peakCount) 个高潮")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.teal)
                }

                HStack(spacing: 6) {
                    ForEach([WorkspaceBeatSyncMode.everyNBeats, .peakDrops, .progressive], id: \.self) { mode in
                        let active = beatSyncConfig.mode == mode
                        Button {
                            beatSyncConfig.mode = mode
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 10, weight: .semibold))
                                Text(mode.displayName)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(active ? .black : .white.opacity(0.85))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(active ? Color.teal : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Sub-parameter step chips
                if beatSyncConfig.mode == .everyNBeats {
                    HStack(spacing: 6) {
                        Text("节奏密度")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach([1, 2, 4, 8], id: \.self) { step in
                            let active = beatSyncConfig.beatStep == step
                            Button {
                                beatSyncConfig.beatStep = step
                                UISelectionFeedbackGenerator().selectionChanged()
                            } label: {
                                Text("每 \(step) 拍")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(active ? .black : .white.opacity(0.85))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(active ? Color.teal : Color.white.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if beatSyncConfig.mode == .peakDrops {
                    HStack(spacing: 6) {
                        Text("高潮步长")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach([1, 2, 3], id: \.self) { step in
                            let active = beatSyncConfig.peakStep == step
                            Button {
                                beatSyncConfig.peakStep = step
                                UISelectionFeedbackGenerator().selectionChanged()
                            } label: {
                                Text("每 \(step) 个高潮")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(active ? .black : .white.opacity(0.85))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(active ? Color.orange : Color.white.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // 2. Target duration & entry cue
            HStack(spacing: 6) {
                Text("目标时长")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                ForEach(targetDurationOptions, id: \.self) { sec in
                    let active = abs(targetDurationSeconds - sec) < 0.1
                    Button {
                        targetDurationSeconds = sec
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        Text("\(Int(sec))s")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(active ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(active ? Color.white : Color.white.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !analysis.recommendedEntries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("进曲点")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        ForEach(analysis.recommendedEntries) { entry in
                            let active = abs(audioEntrySeconds - entry.timeSeconds) < 0.15
                            Button {
                                audioEntrySeconds = min(entry.timeSeconds, max(0, music.durationSeconds - 2.0))
                                UISelectionFeedbackGenerator().selectionChanged()
                            } label: {
                                Text("\(entry.label) \(formatTimeShort(entry.timeSeconds))")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(active ? .black : .white.opacity(0.85))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(active ? Color.teal : Color.white.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().overlay(Color.white.opacity(0.1))

            // 3. Switches (Climax Auto-Transition, Auto Speed Fit, Timeline Beat Snap)
            VStack(spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("高潮切点自动加转场")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("在大鼓点/高潮爆发处自动叠加冲击转场")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $beatSyncConfig.autoClimaxTransition)
                        .labelsHidden()
                        .tint(.teal)
                }

                if beatSyncConfig.autoClimaxTransition {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(WorkspaceBeatSyncConfig.climaxTransitionChoices, id: \.id) { choice in
                                let active = beatSyncConfig.climaxTransitionEffectID == choice.id
                                Button {
                                    beatSyncConfig.climaxTransitionEffectID = choice.id
                                    UISelectionFeedbackGenerator().selectionChanged()
                                } label: {
                                    Text(choice.name)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(active ? .black : .white.opacity(0.85))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(active ? Color.orange : Color.white.opacity(0.09), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("素材偏短时自动微调慢放")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("最低 0.65x 贴合卡点时长，避免黑帧")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $beatSyncConfig.allowAutoSpeedFit)
                        .labelsHidden()
                        .tint(.teal)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("时间线手剪磁吸节拍")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("生成后在工作区微调尾端时自动吸附节拍点")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $beatSyncConfig.snapToBeatsEnabled)
                        .labelsHidden()
                        .tint(.teal)
                }
            }
        }
    }

    private var storyboardPreviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isBeatDrivenActive ? "2. 已按节拍生成分镜（请选素材匹配）" : "2. 分镜节奏编排（按选择顺序自动填入）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("需要 \(effectiveSlots.count) 个素材")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isBeatDrivenActive ? .teal : .white.opacity(0.75))
            }

            if isBeatDrivenActive, let music = selectedMusicItem, let analysis = activeBeatAnalysis {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.teal)
                    Text("已根据《\(music.title)》(\(Int(analysis.bpm.rounded())) BPM) 自动生成 **\(effectiveSlots.count) 个卡点分镜**（约 \(String(format: "%.1fs", effectiveTotalDuration))），点击下方按钮按顺序选择最多 \(effectiveSlots.count) 个素材即可匹配。")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.teal.opacity(0.35), lineWidth: 1)
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(effectiveSlots.enumerated()), id: \.element.id) { idx, slot in
                        let isClimax = effectiveClimaxIndices.contains(idx)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text("镜 \(idx + 1)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(isClimax ? Color.orange : Color(hex: template.accentHex))
                                if isClimax {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                                Text(String(format: "%.1fs", slot.durationSeconds))
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            Text(slot.label)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Text(slot.mediaRequirement.displayBadge)
                                if abs(slot.speed - 1.0) > 0.01 {
                                    Text(String(format: "· %.2gx", slot.speed))
                                        .foregroundStyle(.teal)
                                }
                            }
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(width: 112, alignment: .leading)
                        .background(
                            (isClimax ? Color.orange.opacity(0.14) : Color.white.opacity(0.07)),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isClimax ? Color.orange.opacity(0.45) : Color.clear, lineWidth: 1)
                        )

                        if idx < effectiveSlots.count - 1 {
                            if isBeatDrivenActive && beatSyncConfig.autoClimaxTransition && isClimax {
                                VStack(spacing: 2) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 10))
                                    Text(selectedClimaxTransitionName)
                                        .font(.system(size: 9))
                                }
                                .foregroundStyle(.orange)
                            } else if slot.transitionToNext != .none {
                                VStack(spacing: 2) {
                                    Image(systemName: slot.transitionToNext.systemImage)
                                        .font(.system(size: 10))
                                    Text(slot.transitionToNext.displayName)
                                        .font(.system(size: 9))
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - On-Demand Beat Detection

    private func triggerOnDemandBeatAnalysisIfNeeded(force: Bool = false) {
        guard beatSyncEnabled, let music = selectedMusicItem else { return }
        if !force, beatAnalysisCache[music.id] != nil {
            beatAnalysisError = nil
            return
        }
        let localURL = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: music.localRelativePath)
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            beatAnalysisError = "无法读取音频文件，请先重新导入该曲目"
            return
        }
        beatAnalysisTask?.cancel()
        isAnalyzingBeats = true
        beatAnalysisError = nil
        let targetMusicID = music.id

        beatAnalysisTask = Task {
            let result = await WorkspaceBeatAnalyzer.analyze(url: localURL)
            await MainActor.run {
                guard !Task.isCancelled, selectedMusicID == targetMusicID else { return }
                isAnalyzingBeats = false
                if !result.markers.isEmpty {
                    beatAnalysisCache[targetMusicID] = result
                    if let firstSuggested = result.recommendedEntries.first {
                        audioEntrySeconds = firstSuggested.timeSeconds
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else {
                    beatAnalysisError = "未能从该音频中识别到清晰节拍，请尝试其他曲目"
                }
            }
        }
    }

    private func formatTimeShort(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    private func templateMetaPill(icon: String, text: String, highlighted: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(highlighted ? Color.black : .white.opacity(0.85))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(highlighted ? Color.teal : Color.white.opacity(0.1), in: Capsule())
    }
}

/// Standalone non-isolated View struct for Swift 6 `PhotosPicker` label safety.
private struct SmartTemplateApplyButtonLabel: View {
    let slotCount: Int
    let isPhotoOnly: Bool
    let isVideoOnly: Bool
    let accentHex: UInt32
    var isBeatDriven: Bool = false

    private var noun: String {
        if isPhotoOnly { return "张照片" }
        if isVideoOnly { return "段视频" }
        return "个素材"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isBeatDriven ? "metronome.fill" : "wand.and.stars")
                .font(.system(size: 15, weight: .bold))
            Text(isBeatDriven ? "选择最多 \(slotCount) \(noun)一键卡点成片" : "选择最多 \(slotCount) \(noun)一键成片")
                .font(.system(size: 15, weight: .bold))
        }
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(isBeatDriven ? Color.teal : Color(hex: accentHex), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}
