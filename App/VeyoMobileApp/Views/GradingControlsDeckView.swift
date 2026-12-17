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

struct GradingControlsDeckView: View {
    private enum VideoDeckMode: String, CaseIterable, Identifiable {
        case lut
        case grade
        case rating

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lut: return "LUT"
            case .grade: return "调色"
            case .rating: return "评分"
            }
        }

        var icon: String {
            switch self {
            case .lut: return "cube.transparent"
            case .grade: return "slider.horizontal.3"
            case .rating: return "star.fill"
            }
        }
    }

    let grade: MobileGradeConfiguration
    @Binding var selectedParameter: GradeParameter
    @Binding var selectedGradeSubTab: PhotoGradeSubTab
    @Binding var selectedCurveChannel: ToneCurveChannel
    @Binding var selectedHSLBand: HSLColorBand
    @Binding var selectedPointColorID: UUID?
    let importedLUTs: [ImportedVideoLUT]
    let rating: Int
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
    let onSelectGradeSubTab: (PhotoGradeSubTab) -> Void
    let onChangeToneCurve: (ToneCurveSettings) -> Void
    let onChangeColorMixer: (PhotoColorMixerSettings) -> Void
    let onChangePointColor: (PhotoPointColorSettings) -> Void
    let onToggleSamplingPointColor: (Bool) -> Void
    let onToggleVisualizePointColorRange: () -> Void
    let onSelectPointColorSwatch: (UUID) -> Void
    let onDeletePointColorSwatch: (UUID) -> Void
    let onResetPointColor: () -> Void
    let onCommitColorTools: () -> Void

    @State private var activeMode: VideoDeckMode = .lut
    @Namespace private var videoDeckModeNamespace
    @Namespace private var videoGradeSubTabNamespace

    private var activeValue: Double {
        grade.basic[selectedParameter]
    }

    private var hasAnyLUTChange: Bool {
        grade.inputProfile != .off || grade.lookPresetID != nil
    }

    var body: some View {
        VStack(spacing: isDrawerExpanded ? 10 : 0) {
            DevelopDrawerGrabber(
                isExpanded: isDrawerExpanded,
                collapsedTitle: "LUT / 调色 / 评分",
                onSetExpanded: onToggleDrawer
            )

            if isDrawerExpanded {
                VStack(spacing: 10) {
                    // Mode switcher row: LUT | 调色 | 评分
                    HStack(spacing: 8) {
                        ForEach(VideoDeckMode.allCases) { mode in
                            let selected = activeMode == mode
                            Button {
                                withAnimation(.developPanelSpring) {
                                    activeMode = mode
                                }
                                if mode != .grade {
                                    if isSamplingPointColor {
                                        onToggleSamplingPointColor(false)
                                    }
                                    if isVisualizingPointColorRange {
                                        onToggleVisualizePointColorRange()
                                    }
                                }
                            } label: {
                                Label(mode.title, systemImage: mode.icon)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                    .padding(.horizontal, 12)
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

                        Spacer()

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
                        } else if activeMode == .grade && selectedGradeSubTab == .basic {
                            Button {
                                onResetAll()
                            } label: {
                                Label("全部重置", systemImage: "arrow.counterclockwise")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(!grade.basic.isDefault ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            }
                            .disabled(!isEnabled || grade.basic.isDefault)
                        }
                    }
                    .padding(.horizontal, 2)

                    switch activeMode {
                    case .lut:
                        videoLUTContent
                            .transition(.opacity)
                    case .grade:
                        videoGradingContent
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
                .clipped()
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, isDrawerExpanded ? 10 : 4)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var videoLUTContent: some View {
        VStack(spacing: 10) {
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

            // Row 2: Style Look & Custom .cube LUT Horizontal Card Strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // None / No Look card
                    let isNoneSelected = grade.lookPresetID == nil
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectLookPreset(nil)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "slash.circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isNoneSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                            Text("无风格")
                                .font(.caption2.weight(isNoneSelected ? .semibold : .medium))
                                .foregroundStyle(isNoneSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(width: 68, height: 54)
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

                    // 5 Built-in Cinema Looks
                    ForEach(VideoBuiltInLook.allCases) { look in
                        let isSelected = grade.lookPresetID == look.id
                        let swatch = look.swatchHexPair
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onSelectLookPreset(look.id)
                        } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color(hex: swatch.0), Color(hex: swatch.1)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: 52, height: 18)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(VeyoTheme.border.opacity(0.8), lineWidth: 0.75)
                                    )

                                Text(look.displayName)
                                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .frame(width: 72, height: 54)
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
                    }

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
                            .frame(width: 76, height: 54)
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
                        .frame(width: 74, height: 54)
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

            // Row 3: LUT Intensity Slider (0%–100%), always rendered to keep drawer height fixed
            let hasActiveLook = grade.lookPresetID != nil
            VStack(spacing: 4) {
                HStack {
                    Text("LUT 强度")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)

                    Spacer()

                    Text("\(Int((grade.lutIntensity * 100).rounded()))%")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(hasActiveLook ? VeyoTheme.accent : VeyoTheme.textMuted)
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
                .disabled(!isEnabled || !hasActiveLook)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(VeyoTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .opacity(hasActiveLook ? 1.0 : 0.3)
            .disabled(!isEnabled || !hasActiveLook)
        }
    }

    private var videoGradingContent: some View {
        VStack(spacing: 10) {
            // Sub-tab switcher: 基础 | 曲线 | 混色器
            HStack(spacing: 4) {
                ForEach(PhotoGradeSubTab.allCases) { tab in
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
                    histogram: [],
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
            }
        }
    }

    private var videoBasicGradingContent: some View {
        VStack(spacing: 12) {
            // 1. Single Precision Slider + Reset Current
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

            // 2. Horizontal Parameter Icon Switcher
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(GradeParameter.allCases) { param in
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
                                        .frame(width: 44, height: 34)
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
                            }
                            .frame(minWidth: 50)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }
}
