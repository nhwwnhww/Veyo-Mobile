import SwiftUI
import UIKit
import VeyoMobileCore

extension Animation {
    /// Unified 120Hz ProMotion panel transition curve across all Develop toolbars and preview containers.
    static let developPanelSpring = Animation.spring(duration: 0.30, bounce: 0.06)
}

/// Shared grabber strip at the top of Develop bottom drawer supporting tap & vertical drag only.
struct DevelopDrawerGrabber: View {
    let isExpanded: Bool
    let collapsedTitle: String
    let onSetExpanded: (Bool) -> Void

    var body: some View {
        VStack(spacing: isExpanded ? 0 : 4) {
            Capsule()
                .fill(VeyoTheme.textMuted)
                .frame(width: 38, height: 4)

            if !isExpanded {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                    Text(collapsedTitle)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(VeyoTheme.textSecondary)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: isExpanded ? 24 : 36)
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSetExpanded(!isExpanded)
        }
        .gesture(
            DragGesture(minimumDistance: 8)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dy) > abs(dx) else { return }
                    if dy > 24 && isExpanded {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSetExpanded(false)
                    } else if dy < -24 && !isExpanded {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSetExpanded(true)
                    }
                }
        )
    }
}

/// Item descriptor for the collapsed bottom icon toolbar dock in Photo and Video Develop.
struct DevelopToolbarItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    let isModified: Bool
    let isDisabled: Bool
    var iconTint: Color? = nil
}

/// Collapsed bottom icon + label toolbar dock shared by Photo Develop and Video Develop.
struct DevelopCollapsedToolbar: View {
    let items: [DevelopToolbarItem]
    let onSelect: (String) -> Void
    let onSwipeUp: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSelect(item.id)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon)
                            .font(.system(size: 18, weight: .medium))
                            .frame(height: 22)
                            .foregroundStyle(
                                item.isDisabled
                                    ? VeyoTheme.textMuted
                                    : (item.iconTint ?? VeyoTheme.textPrimary.opacity(0.92))
                            )

                        Text(item.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(item.isDisabled ? VeyoTheme.textMuted : VeyoTheme.textSecondary)
                            .lineLimit(1)

                        Circle()
                            .fill(item.isModified ? VeyoTheme.accent : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(item.isDisabled)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 16)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dy) > abs(dx), dy < -20 else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSwipeUp()
                }
        )
    }
}

/// Shared thumb-friendly 5-star rating panel for both Video and Photo Develop drawers.
struct DevelopRatingPanelView: View {
    let rating: Int
    let isEnabled: Bool
    let onSetRating: (Int) -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("星级评分", systemImage: "star.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)

                Spacer()

                Text(rating > 0 ? "\(rating) 星" : "未评分")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(rating > 0 ? VeyoTheme.ratingStar : VeyoTheme.textMuted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(VeyoTheme.controlSurface, in: Capsule())

                Button("清除评分") {
                    onSetRating(0)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(rating > 0 ? VeyoTheme.destructive : VeyoTheme.textMuted)
                .disabled(!isEnabled || rating == 0)
            }

            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { star in
                    let active = rating >= star
                    Button {
                        onSetRating(rating == star ? 0 : star)
                    } label: {
                        Image(systemName: active ? "star.fill" : "star")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(active ? VeyoTheme.ratingStar : VeyoTheme.textMuted)
                            .frame(minWidth: 48, maxWidth: .infinity, minHeight: 50)
                            .background(
                                active ? VeyoTheme.ratingStar.opacity(0.14) : VeyoTheme.controlSurface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(active ? VeyoTheme.ratingStar.opacity(0.55) : VeyoTheme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .accessibilityLabel("\(star) 星")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}

enum VideoDevelopDeckMode: String, CaseIterable, Identifiable {
    case lut
    case filter
    case grade
    case mask
    case denoise
    case trim
    case rating

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lut: return "LUT"
        case .filter: return "滤镜"
        case .grade: return "调色"
        case .mask: return "蒙版"
        case .denoise: return "降噪"
        case .trim: return "剪辑"
        case .rating: return "评分"
        }
    }

    var icon: String {
        switch self {
        case .lut: return "cube.transparent"
        case .filter: return "camera.filters"
        case .grade: return "slider.horizontal.3"
        case .mask: return "theatermask.and.paintbrush"
        case .denoise: return "sparkles"
        case .trim: return "scissors"
        case .rating: return "star.fill"
        }
    }
}

struct GradingControlsDeckView: View {

    let grade: MobileGradeConfiguration
    @Binding var selectedParameter: GradeParameter
    @Binding var selectedGradeSubTab: VideoGradeSubTab
    @Binding var selectedCurveChannel: ToneCurveChannel
    @Binding var selectedHSLBand: HSLColorBand
    @Binding var selectedPointColorID: UUID?
    let importedLUTs: [ImportedVideoLUT]
    let userVideoPresets: [VideoFilmLookPreset]
    let videoFilterThumbnails: [String: UIImage]
    let videoHistogram: [Float]
    let rating: Int
    let durationSeconds: Double
    let currentTimeSeconds: Double
    let fps: Double
    let isPlaying: Bool
    let trimFilmstrip: [UIImage]
    let isDrawerExpanded: Bool
    let isEnabled: Bool
    let hasSelectedItem: Bool
    let isSamplingPointColor: Bool
    let isVisualizingPointColorRange: Bool
    let onToggleDrawer: (Bool) -> Void
    let onSetRating: (Int) -> Void
    let onSelectProfile: (ColorInputProfile) -> Void
    let onSelectLookPreset: (String?) -> Void
    let onChangeLUTIntensity: (Double) -> Void
    let onResetLUT: () -> Void
    let onImportCubeLUT: () -> Void
    let onDeleteCustomLUT: (ImportedVideoLUT) -> Void
    let onChangeValue: (Double) -> Void
    let onResetSelected: () -> Void
    let onResetAll: () -> Void
    let onSelectGradeSubTab: (VideoGradeSubTab) -> Void
    let onChangeToneCurve: (ToneCurveSettings) -> Void
    let onChangeColorMixer: (PhotoColorMixerSettings) -> Void
    let onChangePointColor: (PhotoPointColorSettings) -> Void
    let onToggleSamplingPointColor: (Bool) -> Void
    let onToggleVisualizePointColorRange: () -> Void
    let onSelectPointColorSwatch: (UUID) -> Void
    let onDeletePointColorSwatch: (UUID) -> Void
    let onResetPointColor: () -> Void
    let onCommitColorTools: () -> Void
    let onUpdateEffects: ((inout VideoEffectsSettings) -> Void) -> Void
    let onResetEffects: () -> Void
    let onCommitEffects: () -> Void
    let onLoadTrimFilmstrip: () -> Void
    let onTogglePlay: () -> Void
    let onUpdateTrimRange: (Double, Double, Double?) -> Void
    let onCommitTrimRange: (Double?) -> Void
    let onScrubStart: () -> Void
    let onScrubChange: (Double) -> Void
    let onScrubEnd: (Double) -> Void
    let onSetTrimStartToCurrent: () -> Void
    let onSetTrimEndToCurrent: () -> Void
    let onResetTrimRange: () -> Void
    let activeFilmLookID: UUID?
    let filmLookIntensity: Double
    let filmLookPreserveBalance: Bool
    let onSelectFilmLook: (VideoFilmLookPreset) -> Void
    let onClearFilmLook: () -> Void
    let onChangeFilmLookIntensity: (Double) -> Void
    let onToggleFilmLookPreserveBalance: () -> Void
    let onSaveCustomVideoPreset: (String) -> Void
    let onRenameCustomVideoPreset: (UUID, String) -> Void
    let onDeleteCustomVideoPreset: (UUID) -> Void
    let onEnsureVideoFilterThumbnails: () -> Void
    let onOpenSmartGrade: () -> Void
    var videoNoiseAnalysis: VideoNoiseAnalysis? = nil
    var isAnalyzingVideoNoise: Bool = false
    var videoCoreMLSlotStatus: AIDenoiseCoreMLSlotStatus = .unconfigured
    var onUpdateDenoise: ((inout VideoDenoiseSettings) -> Void) -> Void = { _ in }
    var onResetDenoise: () -> Void = {}
    var onAnalyzeVideoNoise: () -> Void = {}
    var selectedVideoMaskID: UUID? = nil
    var isVideoMaskOverlayVisible: Bool = false
    var isGeneratingVideoMask: Bool = false
    var isTrackingVideoMask: Bool = false
    var videoMaskTrackingProgress: Double = 0
    var isDrawingVideoMaskBox: Bool = false
    var isPaintingVideoMaskBrush: Bool = false
    var videoMaskBrushRadius: Double = 0.055
    var onSelectVideoMask: (UUID) -> Void = { _ in }
    var onAddVideoMask: (VideoMaskKind) -> Void = { _ in }
    var onToggleVideoMaskOverlay: () -> Void = {}
    var onToggleDrawVideoMaskBox: (Bool) -> Void = { _ in }
    var onTogglePaintVideoMaskBrush: (Bool) -> Void = { _ in }
    var onChangeVideoMaskBrushRadius: (Double) -> Void = { _ in }
    var onToggleSelectedVideoMaskEnabled: () -> Void = {}
    var onToggleSelectedVideoMaskInverted: () -> Void = {}
    var onUpdateSelectedVideoMaskAdjustments: ((inout VideoMaskAdjustments) -> Void) -> Void = { _ in }
    var onResetSelectedVideoMaskAdjustments: () -> Void = {}
    var onSetVideoMaskTrackingMode: (VideoMaskTrackingMode) -> Void = { _ in }
    var onTrackSelectedVideoMask: () -> Void = {}
    var onCancelVideoMaskTracking: () -> Void = {}
    var onDeleteSelectedVideoMask: () -> Void = {}
    var onClearAllVideoMasks: () -> Void = {}
    var isLandscapeInspector: Bool = false
    var externalMode: VideoDevelopDeckMode? = nil

    @State private var activeMode: VideoDevelopDeckMode = .lut
    @State private var selectedFilterCategory: VideoFilmLookCategory? = nil
    @State private var isShowingSavePresetAlert: Bool = false
    @State private var newPresetNameInput: String = ""
    @State private var renamingPreset: VideoFilmLookPreset? = nil
    @State private var renamePresetInput: String = ""
    @Namespace private var videoDeckModeNamespace
    @Namespace private var videoGradeSubTabNamespace

    private var activeValue: Double {
        grade.basic[selectedParameter]
    }

    private var hasAnyLUTChange: Bool {
        grade.inputProfile != .off || grade.lookPresetID != nil
    }

    private var hasAnyFilterChange: Bool {
        activeFilmLookID != nil
    }

    private var isVideoTrimmed: Bool {
        grade.trimRange.isTrimmed(forDuration: durationSeconds)
    }

    private var videoToolbarItems: [DevelopToolbarItem] {
        let hasGradeChange = !grade.basic.isDefault
            || grade.toneCurve != .default
            || grade.colorMixer != .default
            || grade.pointColor != .default
            || !grade.effects.isDefault
        return [
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.lut.rawValue,
                title: "LUT",
                icon: "cube.transparent",
                isModified: hasAnyLUTChange,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.filter.rawValue,
                title: "滤镜",
                icon: "camera.filters",
                isModified: hasAnyFilterChange,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.grade.rawValue,
                title: "调色",
                icon: "slider.horizontal.3",
                isModified: hasGradeChange,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.mask.rawValue,
                title: "蒙版",
                icon: "theatermask.and.paintbrush",
                isModified: grade.hasActiveMask,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.denoise.rawValue,
                title: "降噪",
                icon: "sparkles",
                isModified: grade.denoise.hasActiveEffect,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.trim.rawValue,
                title: "剪辑",
                icon: "scissors",
                isModified: isVideoTrimmed,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.rating.rawValue,
                title: "评分",
                icon: rating > 0 ? "star.fill" : "star",
                isModified: rating > 0,
                isDisabled: !hasSelectedItem,
                iconTint: rating > 0 ? VeyoTheme.ratingStar : nil
            )
        ]
    }

    private func selectVideoDeckMode(_ mode: VideoDevelopDeckMode) {
        withAnimation(.developPanelSpring) {
            activeMode = mode
        }
        if mode == .filter {
            onEnsureVideoFilterThumbnails()
        }
        if mode == .trim {
            onLoadTrimFilmstrip()
        }
        if mode != .grade {
            if isSamplingPointColor {
                onToggleSamplingPointColor(false)
            }
            if isVisualizingPointColorRange {
                onToggleVisualizePointColorRange()
            }
        }
        if mode != .mask {
            if isDrawingVideoMaskBox {
                onToggleDrawVideoMaskBox(false)
            }
            if isPaintingVideoMaskBrush {
                onTogglePaintVideoMaskBrush(false)
            }
        }
    }

    var body: some View {
        Group {
            if isLandscapeInspector {
                videoModeContent
                    .onAppear {
                        if let externalMode, activeMode != externalMode {
                            selectVideoDeckMode(externalMode)
                        }
                    }
                    .onChange(of: externalMode) { _, newMode in
                        if let newMode, activeMode != newMode {
                            selectVideoDeckMode(newMode)
                        }
                    }
            } else {
                VStack(spacing: isDrawerExpanded ? 10 : 0) {
                    if isDrawerExpanded {
                        DevelopDrawerGrabber(
                            isExpanded: true,
                            collapsedTitle: "",
                            onSetExpanded: onToggleDrawer
                        )

                        VStack(spacing: 10) {
                            // Mode switcher row: LUT | 滤镜 | 调色 | 剪辑 | 评分
                            HStack(spacing: 6) {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(VideoDevelopDeckMode.allCases) { mode in
                                            let selected = activeMode == mode
                                            Button {
                                                selectVideoDeckMode(mode)
                                            } label: {
                                                Label(mode.title, systemImage: mode.icon)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 6)
                                                    .background {
                                                        if selected {
                                                            Capsule()
                                                                .fill(VeyoTheme.activePill)
                                                                .matchedGeometryEffect(id: "videoDeckModePill", in: videoDeckModeNamespace)
                                                        } else {
                                                            Capsule()
                                                                .fill(VeyoTheme.controlSurface)
                                                        }
                                                    }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }

                                if activeMode == .lut {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        onResetLUT()
                                    } label: {
                                        Label("重置 LUT", systemImage: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(hasAnyLUTChange ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || !hasAnyLUTChange)
                                } else if activeMode == .filter {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        onClearFilmLook()
                                    } label: {
                                        Label("清除滤镜", systemImage: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(hasAnyFilterChange ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || !hasAnyFilterChange)
                                } else if activeMode == .grade && selectedGradeSubTab == .basic {
                                    Button {
                                        onResetAll()
                                    } label: {
                                        Label("全部重置", systemImage: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(!grade.basic.isDefault ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || grade.basic.isDefault)
                                } else if activeMode == .grade && selectedGradeSubTab == .effects {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        onResetEffects()
                                    } label: {
                                        Label("重置特效", systemImage: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(!grade.effects.isDefault ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || grade.effects.isDefault)
                                } else if activeMode == .mask {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        onClearAllVideoMasks()
                                    } label: {
                                        Label("清除蒙版", systemImage: "trash")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(!grade.masks.isEmpty ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || grade.masks.isEmpty)
                                } else if activeMode == .denoise {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        onResetDenoise()
                                    } label: {
                                        Label("重置降噪", systemImage: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(grade.denoise.hasActiveEffect ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || !grade.denoise.hasActiveEffect)
                                } else if activeMode == .trim {
                                    Button {
                                        onResetTrimRange()
                                    } label: {
                                        Label("重置剪辑", systemImage: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(isVideoTrimmed ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    }
                                    .disabled(!isEnabled || !isVideoTrimmed)
                                }
                            }
                            .padding(.horizontal, 2)

                            videoModeContent
                        }
                        .clipped()
                        .transition(.opacity)
                    } else {
                        DevelopCollapsedToolbar(
                            items: videoToolbarItems,
                            onSelect: { id in
                                guard let mode = VideoDevelopDeckMode(rawValue: id) else { return }
                                selectVideoDeckMode(mode)
                                onToggleDrawer(true)
                            },
                            onSwipeUp: {
                                onToggleDrawer(true)
                            }
                        )
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, isDrawerExpanded ? 4 : 2)
                .padding(.bottom, isDrawerExpanded ? 10 : 2)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
            }
        }
        .alert("保存为视频预设", isPresented: $isShowingSavePresetAlert) {
            TextField("输入预设名称", text: $newPresetNameInput)
            Button("取消", role: .cancel) {}
            Button("保存") {
                onSaveCustomVideoPreset(newPresetNameInput)
                newPresetNameInput = ""
            }
        } message: {
            Text("将当前调色参数（含曲线、混色器及黑柔/颗粒/暗角特效）保存为我的视频预设")
        }
        .alert(
            "重命名预设",
            isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )
        ) {
            TextField("新名称", text: $renamePresetInput)
            Button("取消", role: .cancel) { renamingPreset = nil }
            Button("确定") {
                if let preset = renamingPreset {
                    onRenameCustomVideoPreset(preset.id, renamePresetInput)
                }
                renamingPreset = nil
            }
        }
    }

    @ViewBuilder
    private var videoModeContent: some View {
        switch activeMode {
        case .lut:
            videoLUTContent
                .transition(.opacity)
        case .filter:
            videoFilterContent
                .transition(.opacity)
        case .grade:
            videoGradingContent
                .transition(.opacity)
        case .mask:
            videoMaskContent
                .transition(.opacity)
        case .denoise:
            videoDenoiseContent
                .transition(.opacity)
        case .trim:
            let bounds = grade.trimRange.resolved(forDuration: durationSeconds)
            VideoTrimPanelView(
                duration: durationSeconds,
                currentTime: currentTimeSeconds,
                fps: fps,
                trimStart: bounds.start,
                trimEnd: bounds.end,
                isTrimmed: isVideoTrimmed,
                isPlaying: isPlaying,
                isEnabled: isEnabled,
                filmstrip: trimFilmstrip,
                onLoadFilmstrip: onLoadTrimFilmstrip,
                onTogglePlay: onTogglePlay,
                onUpdateTrim: onUpdateTrimRange,
                onCommitTrim: onCommitTrimRange,
                onScrubStart: onScrubStart,
                onScrubChange: onScrubChange,
                onScrubEnd: onScrubEnd,
                onSetStartToCurrent: onSetTrimStartToCurrent,
                onSetEndToCurrent: onSetTrimEndToCurrent
            )
            .transition(.opacity)
        case .rating:
            DevelopRatingPanelView(
                rating: rating,
                isEnabled: hasSelectedItem,
                onSetRating: onSetRating
            )
            .transition(.opacity)
        }
    }

    private var videoLUTContent: some View {
        VStack(spacing: 10) {
            // Row 0: Smart Auto-Grade & Technical LUT Hint
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onOpenSmartGrade()
                } label: {
                    Label("智能调色", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)

                Spacer()

                Text("色彩空间还原 / 3D LUT")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VeyoTheme.textMuted)
            }

            // Row 1: Technical CST One-Tap Profile Switcher
            HStack(spacing: 6) {
                ForEach(ColorInputProfile.allCases) { profile in
                    let isSelected = grade.inputProfile == profile
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectProfile(profile)
                    } label: {
                        Text(profile.pillLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                }
            }

            // Row 2: Technical .cube 3D LUT Horizontal Card Strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // None / No LUT card
                    let isNoneSelected = grade.lookPresetID == nil
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectLookPreset(nil)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "slash.circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isNoneSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                            Text("无 LUT")
                                .font(.caption2.weight(isNoneSelected ? .semibold : .medium))
                                .foregroundStyle(isNoneSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(width: 72, height: 54)
                        .background(
                            isNoneSelected ? VeyoTheme.accent.opacity(0.14) : VeyoTheme.controlSurface,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isNoneSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isNoneSelected ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)

                    // User-Imported .cube 3D LUTs (long-press context menu to delete)
                    ForEach(importedLUTs) { lut in
                        let isSelected = grade.lookPresetID == lut.id
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onSelectLookPreset(lut.id)
                        } label: {
                            VStack(spacing: 4) {
                                HStack(spacing: 3) {
                                    Image(systemName: "cube.transparent")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("CUBE")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                }
                                .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)

                                Text(lut.name)
                                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.horizontal, 5)
                            }
                            .frame(width: 82, height: 54)
                            .background(
                                isSelected ? VeyoTheme.accent.opacity(0.14) : VeyoTheme.controlSurface,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 1.5 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!isEnabled)
                        .contextMenu {
                            Button(role: .destructive) {
                                onDeleteCustomLUT(lut)
                            } label: {
                                Label("删除 LUT", systemImage: "trash")
                            }
                        }
                    }

                    // Trailing "+ 导入 .cube" Button
                    Button {
                        onImportCubeLUT()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(VeyoTheme.accent)
                            Text("导入 .cube")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(width: 78, height: 54)
                        .background(
                            VeyoTheme.canvas.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(VeyoTheme.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            }

            // Row 3: Technical LUT Intensity Slider (0%–100%)
            let hasActiveLUT = grade.lookPresetID != nil
            VStack(spacing: 4) {
                HStack {
                    Text("LUT 强度")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)

                    Spacer()

                    Text("\(Int((grade.lutIntensity * 100).rounded()))%")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(hasActiveLUT ? VeyoTheme.accent : VeyoTheme.textMuted)
                }

                VeyoPrecisionSlider(
                    value: Binding(
                        get: { grade.lutIntensity },
                        set: { onChangeLUTIntensity($0) }
                    ),
                    range: 0.0...1.0,
                    step: 0.01,
                    showsTicks: false
                )
                .disabled(!isEnabled || !hasActiveLUT)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .opacity(hasActiveLUT ? 1.0 : 0.3)
            .disabled(!isEnabled || !hasActiveLUT)
        }
    }

    private var filteredVideoPresets: [VideoFilmLookPreset] {
        let allPresets = userVideoPresets + VideoFilmLookPreset.builtInPresets
        guard let category = selectedFilterCategory else {
            return VideoFilmLookPreset.builtInPresets + userVideoPresets
        }
        if category == .custom {
            return userVideoPresets
        }
        return allPresets.filter { $0.category == category }
    }

    private var videoFilterContent: some View {
        VStack(spacing: 10) {
            // Row 0: Category Filter Pills (全部 / 胶片 / 日系人像 / 电影 / 日常 / 黑白 / 我的预设)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterCategoryPill(title: "全部", isSelected: selectedFilterCategory == nil) {
                        selectedFilterCategory = nil
                    }
                    ForEach(VideoFilmLookCategory.allCases) { category in
                        filterCategoryPill(
                            title: category.displayName,
                            isSelected: selectedFilterCategory == category
                        ) {
                            selectedFilterCategory = category
                        }
                    }
                }
                .padding(.horizontal, 2)
            }

            // Row 1: Preserve Balance Toggle + Save Custom Preset Action
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onToggleFilmLookPreserveBalance()
                } label: {
                    Label(
                        filmLookPreserveBalance ? "保留平衡" : "覆盖平衡",
                        systemImage: filmLookPreserveBalance ? "lock.fill" : "lock.open"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(filmLookPreserveBalance ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        filmLookPreserveBalance ? VeyoTheme.accent.opacity(0.14) : VeyoTheme.controlSurface,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            filmLookPreserveBalance ? VeyoTheme.accent.opacity(0.6) : VeyoTheme.border,
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)

                Spacer()

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    newPresetNameInput = ""
                    isShowingSavePresetAlert = true
                } label: {
                    Label("保存预设", systemImage: "plus.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
            }

            // Row 2: Live Video Frame Thumbnail Strip (Portrait) or 3-Column Grid (Landscape Inspector)
            if isLandscapeInspector {
                let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
                LazyVGrid(columns: gridColumns, spacing: 6) {
                    videoFilterCardsContent(isFlexibleWidth: true)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        videoFilterCardsContent(isFlexibleWidth: false)
                    }
                    .padding(.horizontal, 2)
                }
            }

            // Row 3: Filter Intensity Slider (0%–100%)
            let hasActiveFilter = activeFilmLookID != nil
            VStack(spacing: 4) {
                HStack {
                    Text("滤镜强度")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)

                    Spacer()

                    Text("\(Int((filmLookIntensity * 100).rounded()))%")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(hasActiveFilter ? VeyoTheme.accent : VeyoTheme.textMuted)
                }

                VeyoPrecisionSlider(
                    value: Binding(
                        get: { filmLookIntensity },
                        set: { onChangeFilmLookIntensity($0) }
                    ),
                    range: 0.0...1.0,
                    step: 0.01,
                    showsTicks: false
                )
                .disabled(!isEnabled || !hasActiveFilter)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .opacity(hasActiveFilter ? 1.0 : 0.3)
            .disabled(!isEnabled || !hasActiveFilter)
        }
        .onAppear {
            onEnsureVideoFilterThumbnails()
        }
    }

    private func filterCategoryPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(.caption2.weight(isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func videoFilterCardsContent(isFlexibleWidth: Bool) -> some View {
        let isNoneSelected = activeFilmLookID == nil
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onClearFilmLook()
        } label: {
            videoFilterThumbnailCard(
                title: "无滤镜",
                thumbnail: videoFilterThumbnails["none"],
                swatchHexes: [],
                isSelected: isNoneSelected,
                isNoneCard: true,
                isCustom: false,
                isFlexibleWidth: isFlexibleWidth
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)

        if selectedFilterCategory == .custom && userVideoPresets.isEmpty {
            VStack(spacing: 4) {
                Image(systemName: "bookmark.slash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textMuted)
                Text("点击右上角保存当前调色")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(VeyoTheme.textMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: isFlexibleWidth ? .infinity : 150)
            .frame(width: isFlexibleWidth ? nil : 150, height: isFlexibleWidth ? 72 : 78)
            .background(VeyoTheme.canvas.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(VeyoTheme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
        } else {
            ForEach(filteredVideoPresets) { preset in
                let isSelected = activeFilmLookID == preset.id
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSelectFilmLook(preset)
                } label: {
                    videoFilterThumbnailCard(
                        title: preset.name,
                        thumbnail: videoFilterThumbnails[preset.id.uuidString],
                        swatchHexes: preset.swatchHexes,
                        isSelected: isSelected,
                        isNoneCard: false,
                        isCustom: !preset.isBuiltIn,
                        isFlexibleWidth: isFlexibleWidth
                    )
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .contextMenu {
                    if !preset.isBuiltIn {
                        Button {
                            renamePresetInput = preset.name
                            renamingPreset = preset
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            onDeleteCustomVideoPreset(preset.id)
                        } label: {
                            Label("删除预设", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func videoFilterThumbnailCard(
        title: String,
        thumbnail: UIImage?,
        swatchHexes: [String],
        isSelected: Bool,
        isNoneCard: Bool,
        isCustom: Bool,
        isFlexibleWidth: Bool = false
    ) -> some View {
        let swatchColors = swatchHexes.map { Color(hex: $0) }
        let cardHeight: CGFloat = isFlexibleWidth ? 72 : 78
        return ZStack(alignment: .bottom) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else if isNoneCard {
                    ZStack {
                        VeyoTheme.controlSurface
                        Image(systemName: "slash.circle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                            .offset(y: -8)
                    }
                } else {
                    LinearGradient(
                        colors: swatchColors.isEmpty ? [VeyoTheme.controlSurface, VeyoTheme.canvas] : swatchColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
            .frame(maxWidth: isFlexibleWidth ? .infinity : 72)
            .frame(width: isFlexibleWidth ? nil : 72, height: cardHeight)
            .clipped()

            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 28)

            HStack(spacing: 2) {
                if isCustom {
                    Image(systemName: "person.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(VeyoTheme.accent)
                }
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .bold : .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 5)
        }
        .frame(maxWidth: isFlexibleWidth ? .infinity : 72)
        .frame(width: isFlexibleWidth ? nil : 72, height: cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 2 : 1)
        )
    }

    private var videoGradingContent: some View {
        VStack(spacing: 10) {
            // Sub-tab switcher: 基础 | 曲线 | 混色器 | 特效
            HStack(spacing: 4) {
                ForEach(VideoGradeSubTab.allCases) { tab in
                    let isSelected = selectedGradeSubTab == tab
                    Button {
                        withAnimation(.developPanelSpring) {
                            onSelectGradeSubTab(tab)
                        }
                    } label: {
                        Text(tab.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(VeyoTheme.activePill)
                                        .matchedGeometryEffect(id: "videoGradeSubTabPill", in: videoGradeSubTabNamespace)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                }
            }
            .padding(2)
            .background(VeyoTheme.controlSurface, in: Capsule())

            switch selectedGradeSubTab {
            case .basic:
                videoBasicGradingContent
                    .transition(.opacity)
            case .curve:
                PhotoToneCurvePanelView(
                    toneCurve: Binding(
                        get: { grade.toneCurve },
                        set: { onChangeToneCurve($0) }
                    ),
                    activeChannel: $selectedCurveChannel,
                    histogram: videoHistogram,
                    onCommit: onCommitColorTools
                )
                .disabled(!isEnabled)
                .transition(.opacity)
            case .mixer:
                PhotoColorMixerPanelView(
                    colorMixer: Binding(
                        get: { grade.colorMixer },
                        set: { onChangeColorMixer($0) }
                    ),
                    pointColor: Binding(
                        get: { grade.pointColor },
                        set: { onChangePointColor($0) }
                    ),
                    selectedHSLBand: $selectedHSLBand,
                    selectedPointColorID: $selectedPointColorID,
                    isSamplingPointColor: isSamplingPointColor,
                    isVisualizingPointColorRange: isVisualizingPointColorRange,
                    onToggleSamplingPointColor: onToggleSamplingPointColor,
                    onToggleVisualizeRange: onToggleVisualizePointColorRange,
                    onSelectPointColorSwatch: onSelectPointColorSwatch,
                    onDeletePointColorSwatch: onDeletePointColorSwatch,
                    onResetPointColor: onResetPointColor,
                    onCommit: onCommitColorTools
                )
                .disabled(!isEnabled)
                .transition(.opacity)
            case .effects:
                videoEffectsContent
                    .transition(.opacity)
            }
        }
    }

    private var videoEffectsContent: some View {
        VStack(spacing: 10) {
            // 1. 黑柔高光 (Black Mist Bloom)
            videoEffectSliderRow(
                title: "黑柔高光",
                icon: "sun.haze.fill",
                valueText: "\(Int(grade.effects.bloom.rounded()))",
                isModified: grade.effects.bloom > 0.5,
                value: Binding(
                    get: { grade.effects.bloom },
                    set: { val in onUpdateEffects { $0.bloom = val } }
                ),
                range: 0...100,
                step: 1
            )

            // 2. 胶片颗粒 (Organic Film Grain)
            videoEffectSliderRow(
                title: "胶片颗粒",
                icon: "circle.dotted",
                valueText: "\(Int(grade.effects.grain.rounded()))",
                isModified: grade.effects.grain > 0.5,
                value: Binding(
                    get: { grade.effects.grain },
                    set: { val in onUpdateEffects { $0.grain = val } }
                ),
                range: 0...100,
                step: 1
            )

            // 3. 暗角 / 防暗角 (Bidirectional Vignette)
            let vigVal = Int(grade.effects.vignette.rounded())
            let vigLabel = vigVal < 0 ? "暗角 \(vigVal)" : (vigVal > 0 ? "去暗角 +\(vigVal)" : "0")
            videoEffectSliderRow(
                title: "暗角 / 防暗角",
                icon: "camera.aperture",
                valueText: vigLabel,
                isModified: abs(grade.effects.vignette) > 0.5,
                value: Binding(
                    get: { grade.effects.vignette },
                    set: { val in onUpdateEffects { $0.vignette = val } }
                ),
                range: -100...100,
                step: 1
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
        .disabled(!isEnabled)
    }

    private func videoEffectSliderRow(
        title: String,
        icon: String,
        valueText: String,
        isModified: Bool,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isModified ? VeyoTheme.accent : VeyoTheme.textSecondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isModified ? VeyoTheme.accent : VeyoTheme.textMuted)
            }

            VeyoPrecisionSlider(
                value: value,
                range: range,
                step: step,
                showsTicks: false
            )
        }
    }

    private var selectedVideoMaskLayer: VideoMaskLayer? {
        if let id = selectedVideoMaskID,
           let matched = grade.masks.first(where: { $0.id == id }) {
            return matched
        }
        return grade.masks.first
    }

    private var videoMaskContent: some View {
        let activeMask = selectedVideoMaskLayer
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("新建视频蒙版")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                        Spacer()
                        if isGeneratingVideoMask {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("识别中…")
                                    .font(.caption2)
                                    .foregroundStyle(VeyoTheme.accent)
                            }
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            videoMaskCreateButton(
                                title: "框选",
                                icon: "rectangle.dashed",
                                isActive: isDrawingVideoMaskBox
                            ) {
                                onToggleDrawVideoMaskBox(!isDrawingVideoMaskBox)
                            }
                            videoMaskCreateButton(
                                title: "魔术笔",
                                icon: "wand.and.stars",
                                isActive: isPaintingVideoMaskBrush
                            ) {
                                onTogglePaintVideoMaskBrush(!isPaintingVideoMaskBrush)
                            }
                            ForEach([VideoMaskKind.person, .subject, .sky, .water, .mountain, .object]) { kind in
                                videoMaskCreateButton(
                                    title: kind.displayName,
                                    icon: kind.systemImage,
                                    isActive: false
                                ) {
                                    onAddVideoMask(kind)
                                }
                            }
                        }
                    }
                }

                if isDrawingVideoMaskBox {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.draw")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.accent)
                        Text("在上方视频画面拖动框选目标区域，松手即生成锚点蒙版")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                        Spacer()
                        Button("取消") {
                            onToggleDrawVideoMaskBox(false)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(VeyoTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if isPaintingVideoMaskBrush {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "paintbrush.pointed.fill")
                                .font(.caption)
                                .foregroundStyle(VeyoTheme.accent)
                            Text("在画面圈选/涂抹目标区域，松手即生成魔术笔蒙版")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            Button("取消") {
                                onTogglePaintVideoMaskBrush(false)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.accent)
                        }
                        videoEffectSliderRow(
                            title: "画笔大小",
                            icon: "circle.dashed",
                            valueText: "\(Int(round(videoMaskBrushRadius * 1000)))px",
                            isModified: true,
                            value: Binding(
                                get: { videoMaskBrushRadius },
                                set: { onChangeVideoMaskBrushRadius($0) }
                            ),
                            range: 0.02...0.14,
                            step: 0.005
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(VeyoTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if !grade.masks.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(grade.masks) { layer in
                                let isSelected = layer.id == activeMask?.id
                                Button {
                                    onSelectVideoMask(layer.id)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: layer.kind.systemImage)
                                            .font(.caption2)
                                        Text(layer.name)
                                            .font(.caption2.weight(.semibold))
                                        if layer.isInverted {
                                            Text("反")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 3)
                                                .padding(.vertical, 1)
                                                .background(Color.black.opacity(0.25), in: Capsule())
                                        }
                                        if layer.keyframes.count > 1 {
                                            Text("\(layer.keyframes.count)帧")
                                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                                .foregroundStyle(isSelected ? .black.opacity(0.75) : VeyoTheme.textMuted)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(isSelected ? .black : (layer.isEnabled ? VeyoTheme.textPrimary : VeyoTheme.textMuted))
                                    .background(
                                        isSelected ? VeyoTheme.accent : VeyoTheme.surfaceElevated,
                                        in: Capsule()
                                    )
                                    .opacity(layer.isEnabled ? 1.0 : 0.55)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let mask = activeMask {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if isTrackingVideoMask {
                                HStack(spacing: 6) {
                                    ProgressView(value: videoMaskTrackingProgress)
                                        .tint(VeyoTheme.accent)
                                    Text("\(Int(round(videoMaskTrackingProgress * 100)))%")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(VeyoTheme.accent)
                                    Button("停止") {
                                        onCancelVideoMaskTracking()
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.red)
                                }
                            } else {
                                Button {
                                    onTrackSelectedVideoMask()
                                } label: {
                                    Label(
                                        mask.keyframes.count > 1 ? "重新追踪 (\(mask.keyframes.count)关键帧)" : "轻量追踪",
                                        systemImage: "scope"
                                    )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(VeyoTheme.accent, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(!isEnabled || isGeneratingVideoMask)

                                Spacer()

                                Button {
                                    onSetVideoMaskTrackingMode(
                                        mask.trackingMode == .staticAnchor ? .lightweightKeyframes : .staticAnchor
                                    )
                                } label: {
                                    Text(mask.trackingMode == .staticAnchor ? "静态锚点" : "60fps插值")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(VeyoTheme.surfaceElevated, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onSetVideoMaskTrackingMode(.cloudPrecisionReserved)
                                } label: {
                                    Label("精细·云端", systemImage: "icloud")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(VeyoTheme.textMuted)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(VeyoTheme.surfaceElevated.opacity(0.6), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 6) {
                            videoMaskActionChip(
                                title: isVideoMaskOverlayVisible ? "隐藏叠加" : "叠加预览",
                                icon: isVideoMaskOverlayVisible ? "eye.fill" : "eye",
                                isActive: isVideoMaskOverlayVisible,
                                action: onToggleVideoMaskOverlay
                            )
                            videoMaskActionChip(
                                title: "反选",
                                icon: "circle.lefthalf.filled",
                                isActive: mask.isInverted,
                                action: onToggleSelectedVideoMaskInverted
                            )
                            videoMaskActionChip(
                                title: mask.isEnabled ? "已启用" : "已停用",
                                icon: mask.isEnabled ? "checkmark.circle.fill" : "circle",
                                isActive: mask.isEnabled,
                                action: onToggleSelectedVideoMaskEnabled
                            )
                            Spacer()
                            Button {
                                onResetSelectedVideoMaskAdjustments()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(mask.adjustments.hasColorAdjustment ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                                    .padding(6)
                                    .background(VeyoTheme.surfaceElevated, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!mask.adjustments.hasColorAdjustment)

                            Button {
                                onDeleteSelectedVideoMask()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red.opacity(0.85))
                                    .padding(6)
                                    .background(VeyoTheme.surfaceElevated, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(VeyoTheme.border, lineWidth: 1)
                    )

                    VStack(spacing: 10) {
                        videoEffectSliderRow(
                            title: "曝光",
                            icon: "sun.max",
                            valueText: String(format: "%+.2f", mask.adjustments.exposure),
                            isModified: abs(mask.adjustments.exposure) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.exposure },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.exposure = v } }
                            ),
                            range: -2.5...2.5,
                            step: 0.05
                        )
                        videoEffectSliderRow(
                            title: "对比度",
                            icon: "circle.lefthalf.striped.horizontal",
                            valueText: String(format: "%+.0f", mask.adjustments.contrast * 100),
                            isModified: abs(mask.adjustments.contrast) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.contrast },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.contrast = v } }
                            ),
                            range: -1.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "高光",
                            icon: "sun.min",
                            valueText: String(format: "%+.0f", mask.adjustments.highlights * 100),
                            isModified: abs(mask.adjustments.highlights) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.highlights },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.highlights = v } }
                            ),
                            range: -1.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "阴影",
                            icon: "moon.fill",
                            valueText: String(format: "%+.0f", mask.adjustments.shadows * 100),
                            isModified: abs(mask.adjustments.shadows) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.shadows },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.shadows = v } }
                            ),
                            range: -1.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "色温",
                            icon: "thermometer.medium",
                            valueText: String(format: "%+.0f", mask.adjustments.temperature * 100),
                            isModified: abs(mask.adjustments.temperature) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.temperature },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.temperature = v } }
                            ),
                            range: -1.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "色调",
                            icon: "drop.halffull",
                            valueText: String(format: "%+.0f", mask.adjustments.tint * 100),
                            isModified: abs(mask.adjustments.tint) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.tint },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.tint = v } }
                            ),
                            range: -1.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "饱和度",
                            icon: "paintpalette",
                            valueText: String(format: "%+.0f", mask.adjustments.saturation * 100),
                            isModified: abs(mask.adjustments.saturation) > 0.001,
                            value: Binding(
                                get: { mask.adjustments.saturation },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.saturation = v } }
                            ),
                            range: -1.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "边缘羽化",
                            icon: "aqi.medium",
                            valueText: "\(Int(round(mask.adjustments.feather * 100)))%",
                            isModified: abs(mask.adjustments.feather - 0.18) > 0.01,
                            value: Binding(
                                get: { mask.adjustments.feather },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.feather = v } }
                            ),
                            range: 0.0...1.0,
                            step: 0.02
                        )
                        videoEffectSliderRow(
                            title: "不透明度",
                            icon: "circle.dotted.circle",
                            valueText: "\(Int(round(mask.adjustments.opacity * 100)))%",
                            isModified: mask.adjustments.opacity < 0.99,
                            value: Binding(
                                get: { mask.adjustments.opacity },
                                set: { v in onUpdateSelectedVideoMaskAdjustments { $0.opacity = v } }
                            ),
                            range: 0.0...1.0,
                            step: 0.02
                        )
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "theatermask.and.paintbrush")
                            .font(.title3)
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text("点击上方按钮快速框选、魔术笔圈选或自动识别人物/天空/海面/山川")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .multilineTextAlignment(.center)
                        Text("采用稀疏关键帧追踪 + Metal 60fps 实时插值，优先保障手机流畅度")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textMuted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 12)
                    .background(VeyoTheme.canvas.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.vertical, 2)
        }
        .frame(maxHeight: isLandscapeInspector ? .infinity : 250)
    }

    private func videoMaskCreateButton(
        title: String,
        icon: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .foregroundStyle(isActive ? .black : VeyoTheme.textPrimary)
            .background(
                isActive ? VeyoTheme.accent : VeyoTheme.surfaceElevated,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(isActive ? VeyoTheme.accent : VeyoTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isGeneratingVideoMask)
    }

    private func videoMaskActionChip(
        title: String,
        icon: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(isActive ? VeyoTheme.accent : VeyoTheme.textSecondary)
            .background(
                isActive ? VeyoTheme.accent.opacity(0.14) : VeyoTheme.surfaceElevated,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }

    private var videoDenoiseContent: some View {
        let denoise = grade.denoise
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onUpdateDenoise { d in
                        d.isEnabled.toggle()
                        if d.isEnabled && d.strength <= 0.1 {
                            d.strength = 35.0
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: denoise.isEnabled ? "sparkles" : "sparkle")
                            .font(.system(size: 12, weight: .semibold))
                        Text(denoise.isEnabled ? "AI 降噪已开启" : "开启 AI 降噪")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(denoise.isEnabled ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(denoise.isEnabled ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)

                Button {
                    onAnalyzeVideoNoise()
                } label: {
                    HStack(spacing: 5) {
                        if isAnalyzingVideoNoise {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(VeyoTheme.accent)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(isAnalyzingVideoNoise ? "评估中…" : "AI 帧噪点评估")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled || isAnalyzingVideoNoise)

                Spacer(minLength: 4)

                Text(videoCoreMLSlotStatus.isReady ? videoCoreMLSlotStatus.badgeText : "GPU 实时")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }

            if let analysis = videoNoiseAnalysis {
                HStack(spacing: 8) {
                    Text("噪点等级：\(analysis.severityLabel)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Spacer(minLength: 4)
                    Text(String(format: "亮度 %.0f · 彩噪 %.0f", analysis.lumaNoiseScore, analysis.chromaNoiseScore))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            videoEffectSliderRow(
                title: "空域降噪",
                icon: "sparkles",
                valueText: String(format: "%.0f", denoise.strength),
                isModified: denoise.isEnabled && denoise.strength > 0.5,
                value: Binding(
                    get: { denoise.strength },
                    set: { val in
                        onUpdateDenoise { d in
                            d.strength = val
                            if val > 0.5 && !d.isEnabled { d.isEnabled = true }
                        }
                    }
                ),
                range: 0...100,
                step: 1
            )

            videoEffectSliderRow(
                title: "时域防闪烁",
                icon: "film.stack",
                valueText: String(format: "%.0f", denoise.temporalStrength),
                isModified: denoise.isEnabled && abs(denoise.temporalStrength - 50.0) > 0.5,
                value: Binding(
                    get: { denoise.temporalStrength },
                    set: { val in onUpdateDenoise { $0.temporalStrength = val } }
                ),
                range: 0...100,
                step: 1
            )

            videoEffectSliderRow(
                title: "彩噪抑制",
                icon: "paintpalette",
                valueText: String(format: "%.0f", denoise.chromaStrength),
                isModified: denoise.isEnabled && abs(denoise.chromaStrength - 50.0) > 0.5,
                value: Binding(
                    get: { denoise.chromaStrength },
                    set: { val in onUpdateDenoise { $0.chromaStrength = val } }
                ),
                range: 0...100,
                step: 1
            )

            videoEffectSliderRow(
                title: "细节保留",
                icon: "viewfinder",
                valueText: String(format: "%.0f", denoise.detailPreservation),
                isModified: denoise.isEnabled && abs(denoise.detailPreservation - 65.0) > 0.5,
                value: Binding(
                    get: { denoise.detailPreservation },
                    set: { val in onUpdateDenoise { $0.detailPreservation = val } }
                ),
                range: 0...100,
                step: 1
            )
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.45)
    }

    private var videoBasicGradingContent: some View {
        let activeGroup = selectedParameter.group

        return VStack(spacing: 10) {
            // 0. 3-Module Switcher: 白平衡 | 色调 | 偏好
            HStack(spacing: 6) {
                ForEach(BasicGradeGroup.allCases) { group in
                    let isSelected = activeGroup == group
                    let groupModified = GradeParameter.parameters(in: group).contains { abs(grade.basic[$0]) > 1e-4 }
                    Button {
                        if group != activeGroup, let first = GradeParameter.parameters(in: group).first {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.developPanelSpring) {
                                selectedParameter = first
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(group.title)
                                .font(.caption2.weight(isSelected ? .bold : .medium))
                            if groupModified {
                                Circle()
                                    .fill(isSelected ? VeyoTheme.onActivePill : VeyoTheme.accent)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                }
            }

            if isLandscapeInspector {
                // Landscape Inspector: Direct stacked sliders for every parameter in the active group (zero extra taps)
                VStack(spacing: 6) {
                    ForEach(GradeParameter.parameters(in: activeGroup)) { param in
                        let val = grade.basic[param]
                        DevelopCompactSliderRow(
                            title: param.displayName,
                            systemImage: param.systemImage,
                            formattedValue: param.formattedValue(val),
                            isModified: abs(val) > 1e-4,
                            value: Binding(
                                get: { grade.basic[param] },
                                set: { newVal in
                                    selectedParameter = param
                                    onChangeValue(newVal)
                                }
                            ),
                            range: param.range,
                            step: param.step,
                            isEnabled: isEnabled,
                            onReset: {
                                selectedParameter = param
                                onResetSelected()
                            }
                        )
                    }
                }
            } else {
                // Portrait: Single Precision Slider + Horizontal Parameter Icon Switcher
                VStack(spacing: 6) {
                    HStack {
                        Text(selectedParameter.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)

                        Text(selectedParameter.formattedValue(activeValue))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.accent)

                        Spacer()

                        Button {
                            onResetSelected()
                        } label: {
                            Text("重置当前")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(abs(activeValue) > 1e-4 ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        }
                        .disabled(!isEnabled || abs(activeValue) <= 1e-4)
                    }

                    VeyoPrecisionSlider(
                        value: Binding(
                            get: { activeValue },
                            set: { onChangeValue($0) }
                        ),
                        range: selectedParameter.range,
                        step: selectedParameter.step
                    )
                    .disabled(!isEnabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(GradeParameter.parameters(in: activeGroup)) { param in
                            let isSelected = selectedParameter == param
                            let isModified = abs(grade.basic[param]) > 1e-4
                            Button {
                                selectedParameter = param
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack(alignment: .topTrailing) {
                                        Image(systemName: param.systemImage)
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                            .frame(width: 48, height: 34)
                                            .background(
                                                isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            )

                                        if isModified {
                                            Circle()
                                                .fill(VeyoTheme.accent)
                                                .frame(width: 5, height: 5)
                                                .offset(x: -4, y: 4)
                                        }
                                    }

                                    Text(param.displayName)
                                        .font(.caption2.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .frame(minWidth: 54)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
    }
}

// MARK: - Apple Photos-Style Video Trim Panel

private struct VideoTrimPanelView: View {
    private enum ActiveHandle {
        case start
        case end
    }

    let duration: Double
    let currentTime: Double
    let fps: Double
    let trimStart: Double
    let trimEnd: Double
    let isTrimmed: Bool
    let isPlaying: Bool
    let isEnabled: Bool
    let filmstrip: [UIImage]
    let onLoadFilmstrip: () -> Void
    let onTogglePlay: () -> Void
    let onUpdateTrim: (Double, Double, Double?) -> Void
    let onCommitTrim: (Double?) -> Void
    let onScrubStart: () -> Void
    let onScrubChange: (Double) -> Void
    let onScrubEnd: (Double) -> Void
    let onSetStartToCurrent: () -> Void
    let onSetEndToCurrent: () -> Void

    @State private var activeHandle: ActiveHandle?
    @State private var dragInitialStart: Double = 0
    @State private var dragInitialEnd: Double = 0
    @State private var isScrubbingFilmstrip: Bool = false

    private let handleWidth: CGFloat = 18
    private let stripHeight: CGFloat = 54

    private var safeDuration: Double {
        max(0.001, duration)
    }

    private var trimmedDuration: Double {
        max(0, trimEnd - trimStart)
    }

    private var activeFrameColor: Color {
        (isTrimmed || activeHandle != nil) ? VeyoTheme.accent : Color.white.opacity(0.72)
    }

    var body: some View {
        VStack(spacing: 10) {
            // Row 1: In / Out timecode readout + effective trimmed duration badge
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text(formatTrimTime(trimStart))
                        .foregroundStyle(isTrimmed ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text(formatTrimTime(trimEnd))
                        .foregroundStyle(isTrimmed ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                }
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .monospacedDigit()

                Spacer()

                Text(isTrimmed ? "已剪辑 \(formatTrimTime(trimmedDuration))" : "总时长 \(formatTrimTime(duration))")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isTrimmed ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        isTrimmed ? VeyoTheme.accent : VeyoTheme.controlSurface,
                        in: Capsule()
                    )
            }

            // Row 2: Apple Photos-style Play button + Filmstrip with draggable < > trim handles & playhead
            HStack(spacing: 2) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onTogglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(isEnabled ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 40, height: stripHeight)
                        .background(
                            VeyoTheme.controlSurface,
                            in: UnevenRoundedRectangle(
                                topLeadingRadius: 10,
                                bottomLeadingRadius: 10,
                                bottomTrailingRadius: 3,
                                topTrailingRadius: 3,
                                style: .continuous
                            )
                        )
                        .overlay(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 10,
                                bottomLeadingRadius: 10,
                                bottomTrailingRadius: 3,
                                topTrailingRadius: 3,
                                style: .continuous
                            )
                            .stroke(VeyoTheme.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                GeometryReader { geo in
                    let totalWidth = max(handleWidth * 2 + 20, geo.size.width)
                    let trackWidth = max(1, totalWidth - handleWidth * 2)
                    let startRatio = CGFloat(min(max(trimStart / safeDuration, 0), 1))
                    let endRatio = CGFloat(min(max(trimEnd / safeDuration, 0), 1))
                    let playheadRatio = CGFloat(min(max(currentTime / safeDuration, 0), 1))
                    let leftEdgeX = handleWidth + startRatio * trackWidth
                    let rightEdgeX = handleWidth + endRatio * trackWidth
                    let playheadX = handleWidth + playheadRatio * trackWidth
                    let activeWidth = max(0, rightEdgeX - leftEdgeX)
                    let minGapSeconds = min(safeDuration, 0.25)

                    ZStack(alignment: .leading) {
                        // Filmstrip background track
                        filmstripTrack(width: trackWidth)
                            .frame(width: trackWidth, height: stripHeight - 6)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .offset(x: handleWidth)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard isEnabled, duration > 0, activeHandle == nil else { return }
                                        if !isScrubbingFilmstrip {
                                            isScrubbingFilmstrip = true
                                            onScrubStart()
                                        }
                                        let fraction = min(max(Double(value.location.x / trackWidth), 0), 1)
                                        onScrubChange(fraction * safeDuration)
                                    }
                                    .onEnded { value in
                                        guard isScrubbingFilmstrip else { return }
                                        isScrubbingFilmstrip = false
                                        let fraction = min(max(Double(value.location.x / trackWidth), 0), 1)
                                        onScrubEnd(fraction * safeDuration)
                                    }
                            )

                        // Dimmed trimmed-out regions (left & right)
                        if startRatio > 0.001 {
                            Rectangle()
                                .fill(Color.black.opacity(0.64))
                                .frame(width: max(0, leftEdgeX - handleWidth), height: stripHeight - 6)
                                .offset(x: handleWidth)
                                .allowsHitTesting(false)
                        }

                        if endRatio < 0.999 {
                            Rectangle()
                                .fill(Color.black.opacity(0.64))
                                .frame(width: max(0, (handleWidth + trackWidth) - rightEdgeX), height: stripHeight - 6)
                                .offset(x: rightEdgeX)
                                .allowsHitTesting(false)
                        }

                        // Active top & bottom frame bars
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(activeFrameColor)
                                .frame(width: activeWidth, height: 3)
                            Spacer(minLength: 0)
                            Rectangle()
                                .fill(activeFrameColor)
                                .frame(width: activeWidth, height: 3)
                        }
                        .frame(width: activeWidth, height: stripHeight)
                        .offset(x: leftEdgeX)
                        .allowsHitTesting(false)

                        // White vertical playhead bar
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 3, height: stripHeight - 4)
                            .shadow(color: Color.black.opacity(0.55), radius: 2, x: 0, y: 0)
                            .position(x: playheadX, y: stripHeight / 2)
                            .allowsHitTesting(false)

                        // Left Trim Handle (<)
                        trimHandleView(isLeading: true)
                            .frame(width: 34, height: stripHeight)
                            .contentShape(Rectangle())
                            .position(x: leftEdgeX - handleWidth / 2, y: stripHeight / 2)
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard isEnabled, duration > 0 else { return }
                                        if activeHandle != .start {
                                            activeHandle = .start
                                            dragInitialStart = trimStart
                                            dragInitialEnd = trimEnd
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        }
                                        let deltaSec = Double(value.translation.width / trackWidth) * safeDuration
                                        let maxStart = max(0, dragInitialEnd - minGapSeconds)
                                        let newStart = min(max(0, dragInitialStart + deltaSec), maxStart)
                                        onUpdateTrim(newStart, dragInitialEnd, newStart)
                                    }
                                    .onEnded { value in
                                        guard activeHandle == .start else { return }
                                        let deltaSec = Double(value.translation.width / trackWidth) * safeDuration
                                        let maxStart = max(0, dragInitialEnd - minGapSeconds)
                                        let finalStart = min(max(0, dragInitialStart + deltaSec), maxStart)
                                        activeHandle = nil
                                        onCommitTrim(finalStart)
                                    }
                            )

                        // Right Trim Handle (>)
                        trimHandleView(isLeading: false)
                            .frame(width: 34, height: stripHeight)
                            .contentShape(Rectangle())
                            .position(x: rightEdgeX + handleWidth / 2, y: stripHeight / 2)
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard isEnabled, duration > 0 else { return }
                                        if activeHandle != .end {
                                            activeHandle = .end
                                            dragInitialStart = trimStart
                                            dragInitialEnd = trimEnd
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        }
                                        let deltaSec = Double(value.translation.width / trackWidth) * safeDuration
                                        let minEnd = min(safeDuration, dragInitialStart + minGapSeconds)
                                        let newEnd = max(min(safeDuration, dragInitialEnd + deltaSec), minEnd)
                                        onUpdateTrim(dragInitialStart, newEnd, newEnd)
                                    }
                                    .onEnded { value in
                                        guard activeHandle == .end else { return }
                                        let deltaSec = Double(value.translation.width / trackWidth) * safeDuration
                                        let minEnd = min(safeDuration, dragInitialStart + minGapSeconds)
                                        let finalEnd = max(min(safeDuration, dragInitialEnd + deltaSec), minEnd)
                                        activeHandle = nil
                                        onCommitTrim(finalEnd)
                                    }
                            )
                    }
                    .frame(width: totalWidth, height: stripHeight)
                    .background(
                        VeyoTheme.canvas.opacity(0.9),
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 3,
                            bottomLeadingRadius: 3,
                            bottomTrailingRadius: 10,
                            topTrailingRadius: 10,
                            style: .continuous
                        )
                    )
                }
                .frame(height: stripHeight)
            }

            // Row 3: Quick In/Out point buttons + subtle guidance
            HStack(spacing: 8) {
                Button {
                    onSetStartToCurrent()
                } label: {
                    Label("设为入点", systemImage: "arrow.right.to.line")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isEnabled ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled || duration <= 0.25)

                Button {
                    onSetEndToCurrent()
                } label: {
                    Label("设为出点", systemImage: "arrow.left.to.line")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isEnabled ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled || duration <= 0.25)

                Spacer()

                Text("拖动两侧手柄修剪")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textMuted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
        .onAppear {
            onLoadFilmstrip()
        }
        .onChange(of: duration) { _, _ in
            onLoadFilmstrip()
        }
    }

    @ViewBuilder
    private func filmstripTrack(width: CGFloat) -> some View {
        if filmstrip.isEmpty {
            HStack(spacing: 1) {
                ForEach(0..<10, id: \.self) { _ in
                    Rectangle()
                        .fill(VeyoTheme.controlSurface.opacity(0.85))
                }
            }
        } else {
            let slotWidth = width / CGFloat(max(1, filmstrip.count))
            HStack(spacing: 0) {
                ForEach(Array(filmstrip.enumerated()), id: \.offset) { _, image in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: slotWidth, height: stripHeight - 6)
                        .clipped()
                }
            }
        }
    }

    private func trimHandleView(isLeading: Bool) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isLeading ? 6 : 0,
            bottomLeadingRadius: isLeading ? 6 : 0,
            bottomTrailingRadius: isLeading ? 0 : 6,
            topTrailingRadius: isLeading ? 0 : 6,
            style: .continuous
        )
        return ZStack {
            shape
                .fill(activeFrameColor)
                .frame(width: handleWidth, height: stripHeight)
            Image(systemName: isLeading ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle((isTrimmed || activeHandle != nil) ? VeyoTheme.onAccent : Color.black.opacity(0.85))
        }
    }

    private func formatTrimTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00.0" }
        let totalTenths = Int((seconds * 10.0).rounded())
        let tenths = totalTenths % 10
        let totalSecs = totalTenths / 10
        let mins = totalSecs / 60
        let secs = totalSecs % 60
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }
}

// MARK: - Video Smart Auto-Grade Sheet (macOS Parity, Mobile Touch Redesign)

struct VideoSmartGradeSheetView: View {
    @Bindable var viewModel: DarkroomViewModel

    var body: some View {
        VStack(spacing: 14) {
            // Header
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("视频智能调色")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }

                if let analysis = viewModel.videoSmartGradeAnalysis {
                    Label(analysis.sceneTag.displayName, systemImage: analysis.sceneTag.symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                }

                Spacer()

                Button("取消") {
                    viewModel.cancelVideoSmartGrade()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)

                Button("应用方案") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.commitVideoSmartGrade()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    viewModel.videoSmartGradeAnalysis != nil ? VeyoTheme.accent : VeyoTheme.controlSurface,
                    in: Capsule()
                )
                .disabled(viewModel.videoSmartGradeAnalysis == nil || viewModel.isAnalyzingVideoSmartGrade)
            }

            if viewModel.isAnalyzingVideoSmartGrade {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(VeyoTheme.accent)
                        .scaleEffect(1.15)
                    Text("正在分析视频光比与场景…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Text("自动采样关键帧，结合 CST 色彩空间与人像/夜景语义特征生成方案")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 32)
            } else if let analysis = viewModel.videoSmartGradeAnalysis {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        // Diagnosis Tags
                        if !analysis.diagnosisTags.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(analysis.diagnosisTags, id: \.self) { tag in
                                        Text(tag)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(VeyoTheme.textSecondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(VeyoTheme.controlSurface, in: Capsule())
                                            .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 0.75))
                                    }
                                }
                            }
                        }

                        // Optional lighting variance warning
                        if let warning = analysis.lightingVarianceWarning {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(VeyoTheme.warningAmber)
                                Text(warning)
                                    .font(.caption2)
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(VeyoTheme.warningAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(VeyoTheme.warningAmber.opacity(0.45), lineWidth: 1)
                            )
                        }

                        // Balance-only card
                        let isBalanceSelected = viewModel.videoSmartGradeSelectedProposalID == "balance"
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.selectVideoSmartGradeBalanceOnly()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "dial.medium")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(isBalanceSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                                    .frame(width: 34, height: 34)
                                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("仅基础平衡")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                    Text("仅修正曝光、白平衡与反差，不叠加胶片风格")
                                        .font(.caption2)
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isBalanceSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(VeyoTheme.accent)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                isBalanceSelected ? VeyoTheme.accent.opacity(0.12) : VeyoTheme.controlSurface.opacity(0.75),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isBalanceSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isBalanceSelected ? 1.5 : 1)
                            )
                        }
                        .buttonStyle(.plain)

                        // 3 Scene-Matched Proposals
                        VStack(spacing: 8) {
                            ForEach(analysis.proposals) { proposal in
                                let isSelected = viewModel.videoSmartGradeSelectedProposalID == proposal.id
                                let swatchColors = proposal.swatchHexes.map { Color(hex: $0) }
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    viewModel.selectVideoSmartGradeProposal(proposal.id)
                                } label: {
                                    HStack(spacing: 10) {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(
                                                LinearGradient(
                                                    colors: swatchColors.isEmpty ? [VeyoTheme.accent] : swatchColors,
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                )
                                            )
                                            .frame(width: 44, height: 34)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(VeyoTheme.border, lineWidth: 0.75)
                                            )

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(proposal.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(VeyoTheme.textPrimary)
                                            Text(proposal.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(VeyoTheme.textSecondary)
                                                .lineLimit(2)
                                        }

                                        Spacer()

                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(VeyoTheme.accent)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        isSelected ? VeyoTheme.accent.opacity(0.12) : VeyoTheme.controlSurface.opacity(0.75),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 1.5 : 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // Intensity Slider & Preserve Balance Toggle (when a Look proposal is active)
                        if let selectedID = viewModel.videoSmartGradeSelectedProposalID, selectedID != "balance" {
                            VStack(spacing: 8) {
                                HStack {
                                    Text("风格强度")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                    Spacer()
                                    Text("\(Int((viewModel.videoSmartGradeIntensity * 100).rounded()))%")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(VeyoTheme.accent)
                                }

                                VeyoPrecisionSlider(
                                    value: Binding(
                                        get: { viewModel.videoSmartGradeIntensity },
                                        set: { viewModel.updateVideoSmartGradeIntensity($0) }
                                    ),
                                    range: 0.0...1.0,
                                    step: 0.01,
                                    showsTicks: false
                                )

                                Toggle(isOn: Binding(
                                    get: { viewModel.videoSmartGradePreserveBalance },
                                    set: { _ in viewModel.toggleVideoSmartGradePreserveBalance() }
                                )) {
                                    Text("保留自动平衡的曝光与白平衡")
                                        .font(.caption)
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                }
                                .tint(VeyoTheme.accent)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(VeyoTheme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(VeyoTheme.surface.ignoresSafeArea())
    }
}
