import SwiftUI
import UIKit
import VeyoMobileCore

// MARK: - Shared Mode Switcher Pill (Home 方案 B + In-Develop Quick Switch)

/// Compact interactive badge for switching between「调色师」and「萌新」modes.
/// Used both next to the "微影" title on the Home header (方案 B) and in the
/// Photo / Video Develop headers for zero-loss in-place switching.
struct DevelopModeSwitchPill: View {
    let mode: DevelopExperienceMode
    let isCompact: Bool
    let onSelectMode: (DevelopExperienceMode) -> Void

    init(
        mode: DevelopExperienceMode,
        isCompact: Bool = false,
        onSelectMode: @escaping (DevelopExperienceMode) -> Void
    ) {
        self.mode = mode
        self.isCompact = isCompact
        self.onSelectMode = onSelectMode
    }

    var body: some View {
        Menu {
            ForEach(DevelopExperienceMode.allCases) { candidate in
                Button {
                    onSelectMode(candidate)
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(candidate.fullTitle)
                            Text(candidate.subtitle)
                        }
                    } icon: {
                        Image(systemName: candidate == mode ? "checkmark" : candidate.systemImage)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: isCompact ? 10 : 11, weight: .semibold))
                Text(mode.displayName)
                    .font(.system(size: isCompact ? 11 : 12, weight: .bold))
                    .lineLimit(1)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: isCompact ? 8.5 : 9, weight: .bold))
                    .opacity(0.75)
            }
            .foregroundStyle(mode == .beginner ? VeyoTheme.onAccent : VeyoTheme.accent)
            .padding(.horizontal, isCompact ? 8 : 9)
            .padding(.vertical, isCompact ? 4 : 5)
            .background(
                mode == .beginner ? VeyoTheme.accent : VeyoTheme.accent.opacity(0.14),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(
                        mode == .beginner ? VeyoTheme.accent : VeyoTheme.accent.opacity(0.38),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("当前后期模式：\(mode.fullTitle)，点击切换")
    }
}

// MARK: - Beginner Photo Develop Bottom Deck (萌新模式 · 照片后期)

struct BeginnerPhotoDevelopDeckView: View {
    @Bindable var viewModel: DarkroomViewModel
    let isEditingAvailable: Bool
    let onOpenLiquify: () -> Void
    let onEnterCrop: () -> Void
    let onLeaveCrop: () -> Void

    enum Tab: String, CaseIterable, Identifiable {
        case oneTap
        case tune
        case portrait
        case crop

        var id: String { rawValue }

        var title: String {
            switch self {
            case .oneTap: return "一键出片"
            case .tune: return "微调"
            case .portrait: return "人像"
            case .crop: return "裁切"
            }
        }

        var icon: String {
            switch self {
            case .oneTap: return "sparkles"
            case .tune: return "slider.horizontal.3"
            case .portrait: return "person.crop.circle"
            case .crop: return "crop.rotate"
            }
        }
    }

    private enum BeginnerTuneControl: String, CaseIterable, Identifiable {
        case brightness
        case clarity
        case warmth
        case vibrance
        case lightBalance
        case atmosphere

        var id: String { rawValue }

        var title: String {
            switch self {
            case .brightness: return "亮度"
            case .clarity: return "通透度"
            case .warmth: return "冷暖"
            case .vibrance: return "鲜艳度"
            case .lightBalance: return "光影层次"
            case .atmosphere: return "氛围感"
            }
        }

        var icon: String {
            switch self {
            case .brightness: return "sun.max.fill"
            case .clarity: return "aqi.medium"
            case .warmth: return "thermometer.medium"
            case .vibrance: return "paintpalette.fill"
            case .lightBalance: return "circle.lefthalf.filled"
            case .atmosphere: return "sparkle"
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .atmosphere: return 0...100
            default: return -100...100
            }
        }

        func value(from grade: PhotoGradeSettings) -> Double {
            switch self {
            case .brightness:
                return min(max((grade.exposure / 2.0) * 100.0, -100), 100)
            case .clarity:
                return min(max((grade.contrast + grade.dehaze) * 0.5, -100), 100)
            case .warmth:
                return grade.temperature
            case .vibrance:
                return grade.vibrance
            case .lightBalance:
                return min(max((grade.shadows - grade.highlights) * 0.5, -100), 100)
            case .atmosphere:
                return grade.bloom
            }
        }

        func apply(_ newValue: Double, to grade: inout PhotoGradeSettings) {
            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
            switch self {
            case .brightness:
                grade.exposure = (clamped / 100.0) * 2.0
            case .clarity:
                grade.contrast = clamped * 0.72
                grade.dehaze = clamped * 0.45
            case .warmth:
                grade.temperature = clamped
            case .vibrance:
                grade.vibrance = clamped
            case .lightBalance:
                grade.shadows = clamped * 0.85
                grade.highlights = -clamped * 0.70
            case .atmosphere:
                grade.bloom = clamped
                grade.grain = clamped * 0.28
            }
        }

        func formattedValue(_ v: Double) -> String {
            let rounded = Int(v.rounded())
            if self == .atmosphere {
                return "\(rounded)"
            }
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        }
    }

    @State private var activeTab: Tab = .oneTap
    @State private var selectedTune: BeginnerTuneControl = .brightness
    @Namespace private var tabNamespace

    private var portraitCuratedPresets: [PhotoPreset] {
        let preferredNames: Set<String> = ["柯达人像", "日系空气", "黑柔朦胧", "富士经典"]
        let matched = viewModel.builtInPresets.filter { preferredNames.contains($0.name) }
        return matched.isEmpty ? Array(viewModel.builtInPresets.prefix(4)) : matched
    }

    private var hasAnyBeginnerAdjustment: Bool {
        viewModel.photoGrade.hasBasicAdjustments
            || viewModel.photoGrade.bloom > 0.01
            || viewModel.photoGrade.grain > 0.01
    }

    var body: some View {
        VStack(spacing: 10) {
            // Content area for the active tab
            Group {
                switch activeTab {
                case .oneTap:
                    oneTapPanel
                case .tune:
                    tunePanel
                case .portrait:
                    portraitPanel
                case .crop:
                    cropPanel
                }
            }
            .disabled(!isEditingAvailable)
            .opacity(isEditingAvailable ? 1.0 : 0.45)

            Divider()
                .overlay(VeyoTheme.border.opacity(0.65))

            // 4 large-icon scenario tabs
            HStack(spacing: 6) {
                ForEach(Tab.allCases) { tab in
                    let isSelected = activeTab == tab
                    Button {
                        selectTab(tab)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 15, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(VeyoTheme.accent)
                                    .matchedGeometryEffect(id: "beginnerPhotoTabPill", in: tabNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEditingAvailable)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
        .onChange(of: viewModel.isCroppingPhoto) { _, isCropping in
            if !isCropping && activeTab == .crop {
                withAnimation(.developPanelSpring) {
                    activeTab = .oneTap
                }
            }
        }
        .onDisappear {
            if activeTab == .crop {
                onLeaveCrop()
            }
        }
    }

    private func selectTab(_ tab: Tab) {
        guard activeTab != tab else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.developPanelSpring) {
            activeTab = tab
        }
        if tab == .crop {
            onEnterCrop()
        } else {
            onLeaveCrop()
        }
    }

    // MARK: - Tab 1: 一键出片

    private var oneTapPanel: some View {
        let activeID = viewModel.photoGrade.activePresetID
        let hasActivePreset = activeID != nil
        let intensityPercent = Int((viewModel.photoGrade.presetIntensity * 100.0).rounded())
        let thumbs: [String: UIImage] = (viewModel.presetThumbnailsClipID == viewModel.selectedClipID)
            ? viewModel.presetThumbnails
            : [:]

        return VStack(spacing: 10) {
            // Top two prominent smart action buttons
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.openSmartEnhanceSheet()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 13, weight: .bold))
                        Text("AI 智能增强")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.isPersonalStyleSheetPresented = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 13, weight: .semibold))
                        Text("我的风格")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(VeyoTheme.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            // Curated preset strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    presetThumbCard(
                        title: "原图",
                        thumbnail: thumbs[PhotoPreset.originalID],
                        isSelected: activeID == nil
                    ) {
                        viewModel.applyOriginalPreset()
                    }

                    ForEach(viewModel.builtInPresets) { preset in
                        presetThumbCard(
                            title: preset.name,
                            thumbnail: thumbs[preset.id],
                            isSelected: activeID == preset.id
                        ) {
                            viewModel.applyPhotoPreset(preset)
                        }
                    }

                    ForEach(viewModel.activeUserPresets) { preset in
                        presetThumbCard(
                            title: preset.name,
                            thumbnail: thumbs[preset.id],
                            isSelected: activeID == preset.id
                        ) {
                            viewModel.applyPhotoPreset(preset)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            // Single intensity slider (shown when a preset is active)
            if hasActivePreset {
                HStack(spacing: 10) {
                    Text("风格强度")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)

                    VeyoPrecisionSlider(
                        value: Binding(
                            get: { viewModel.photoGrade.presetIntensity },
                            set: { viewModel.updatePresetIntensity($0) }
                        ),
                        range: 0.0...1.0,
                        step: 0.01,
                        onEditingChanged: { editing in
                            if !editing { viewModel.commitPhotoParameterEdit() }
                        }
                    )

                    Text("\(intensityPercent)%")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)
                        .frame(width: 36, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - Tab 2: 微调

    private var tunePanel: some View {
        let currentVal = selectedTune.value(from: viewModel.photoGrade)

        return VStack(spacing: 10) {
            HStack {
                Label(selectedTune.title, systemImage: selectedTune.icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)

                Spacer()

                Text(selectedTune.formattedValue(currentVal))
                    .font(.system(.subheadline, design: .monospaced).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.accent)

                Button("重置") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.resetBeginnerPhotoAdjustments()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(hasAnyBeginnerAdjustment ? VeyoTheme.destructive : VeyoTheme.textMuted)
                .disabled(!hasAnyBeginnerAdjustment)
                .padding(.leading, 6)
            }

            VeyoPrecisionSlider(
                value: Binding(
                    get: { selectedTune.value(from: viewModel.photoGrade) },
                    set: { newVal in
                        viewModel.updateBeginnerPhotoGrade { grade in
                            selectedTune.apply(newVal, to: &grade)
                        }
                    }
                ),
                range: selectedTune.range,
                step: 1.0,
                onEditingChanged: { editing in
                    if !editing { viewModel.commitPhotoParameterEdit() }
                }
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BeginnerTuneControl.allCases) { item in
                        let isSelected = selectedTune == item
                        let itemVal = item.value(from: viewModel.photoGrade)
                        let isModified = abs(itemVal) > 0.5
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedTune = item
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 15, weight: .semibold))
                                Text(item.title)
                                    .font(.caption2.weight(isSelected ? .bold : .medium))
                                    .lineLimit(1)
                                Circle()
                                    .fill(isModified ? (isSelected ? VeyoTheme.onActivePill : VeyoTheme.accent) : Color.clear)
                                    .frame(width: 4, height: 4)
                            }
                            .frame(minWidth: 58, minHeight: 52)
                            .padding(.horizontal, 6)
                            .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .background(
                                isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Tab 3: 人像

    private var portraitPanel: some View {
        let activeID = viewModel.photoGrade.activePresetID
        let thumbs: [String: UIImage] = (viewModel.presetThumbnailsClipID == viewModel.selectedClipID)
            ? viewModel.presetThumbnails
            : [:]

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onOpenLiquify()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.path")
                            .font(.system(size: 13, weight: .bold))
                        Text(viewModel.photoGrade.hasLiquifyAdjustments ? "液化 / 塑形（已调整）" : "液化 / 塑形")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.openSmartEnhanceSheet()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                        Text("AI 肤色光影")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(VeyoTheme.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("精选人像预设")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        presetThumbCard(
                            title: "原图",
                            thumbnail: thumbs[PhotoPreset.originalID],
                            isSelected: activeID == nil
                        ) {
                            viewModel.applyOriginalPreset()
                        }

                        ForEach(portraitCuratedPresets) { preset in
                            presetThumbCard(
                                title: preset.name,
                                thumbnail: thumbs[preset.id],
                                isSelected: activeID == preset.id
                            ) {
                                viewModel.applyPhotoPreset(preset)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Tab 4: 裁切

    private var cropPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.rotatePhoto90Degrees()
                } label: {
                    Label("旋转 90°", systemImage: "rotate.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.resetPhotoCrop()
                } label: {
                    Text("还原画面")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(viewModel.photoGrade.hasCropOrRotation ? VeyoTheme.destructive : VeyoTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.photoGrade.hasCropOrRotation)

                Spacer()

                Button {
                    selectTab(.oneTap)
                } label: {
                    Text("完成")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoCropAspectRatio.allCases) { aspect in
                        let selected = viewModel.photoGrade.cropAspect == aspect
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.setPhotoCropAspect(aspect)
                        } label: {
                            Text(aspect.title)
                                .font(.caption.monospacedDigit().weight(selected ? .bold : .medium))
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(
                                    selected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Shared Thumbnail Card

    private func presetThumbCard(
        title: String,
        thumbnail: UIImage?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VeyoTheme.canvas)

                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(VeyoTheme.textMuted)
                    }
                }
                .frame(width: 56, height: 56)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 2 : 1)
                )

                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: 60)
        }
        .buttonStyle(.plain)
    }
}
