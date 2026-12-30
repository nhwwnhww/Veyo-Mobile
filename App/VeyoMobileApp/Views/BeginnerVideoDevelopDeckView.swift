import SwiftUI
import UIKit
import VeyoMobileCore

// MARK: - Beginner Video Develop Compact Playback Scrubber

struct BeginnerVideoPlaybackBar: View {
    @Bindable var viewModel: DarkroomViewModel

    private var effectiveDuration: Double {
        max(0.01, viewModel.durationSeconds)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(width: 30, height: 30)
                    .background(VeyoTheme.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.hasPlayableVideo)

            Text(formatSeconds(viewModel.currentTimeSeconds))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(VeyoTheme.textSecondary)
                .frame(width: 42, alignment: .leading)

            Slider(
                value: Binding(
                    get: { min(max(viewModel.currentTimeSeconds, 0), effectiveDuration) },
                    set: { viewModel.scrub(to: $0) }
                ),
                in: 0...effectiveDuration,
                onEditingChanged: { editing in
                    if editing {
                        viewModel.beginScrubbing()
                    } else {
                        viewModel.endScrubbing(at: viewModel.currentTimeSeconds)
                    }
                }
            )
            .tint(VeyoTheme.accent)
            .disabled(!viewModel.hasPlayableVideo)

            Text(formatSeconds(viewModel.durationSeconds))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(VeyoTheme.textMuted)
                .frame(width: 42, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private func formatSeconds(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Beginner Video Develop Bottom Deck (萌新模式 · 视频后期)

struct BeginnerVideoDevelopDeckView: View {
    @Bindable var viewModel: DarkroomViewModel

    enum Tab: String, CaseIterable, Identifiable {
        case smartGrade
        case filters
        case tune
        case trim

        var id: String { rawValue }

        var title: String {
            switch self {
            case .smartGrade: return "智能调色"
            case .filters: return "滤镜"
            case .tune: return "微调"
            case .trim: return "剪辑"
            }
        }

        var icon: String {
            switch self {
            case .smartGrade: return "wand.and.stars"
            case .filters: return "camera.filters"
            case .tune: return "slider.horizontal.3"
            case .trim: return "scissors"
            }
        }
    }

    private enum BeginnerVideoTuneControl: String, CaseIterable, Identifiable {
        case brightness
        case clarity
        case warmth
        case vibrance
        case cinemaMood

        var id: String { rawValue }

        var title: String {
            switch self {
            case .brightness: return "亮度"
            case .clarity: return "通透"
            case .warmth: return "冷暖"
            case .vibrance: return "鲜艳"
            case .cinemaMood: return "电影氛围"
            }
        }

        var icon: String {
            switch self {
            case .brightness: return "sun.max.fill"
            case .clarity: return "aqi.medium"
            case .warmth: return "thermometer.medium"
            case .vibrance: return "paintpalette.fill"
            case .cinemaMood: return "film"
            }
        }

        var range: ClosedRange<Double> {
            switch self {
            case .cinemaMood: return 0...100
            default: return -100...100
            }
        }

        func value(from grade: MobileGradeConfiguration) -> Double {
            switch self {
            case .brightness:
                return min(max((grade.basic.exposure / 2.0) * 100.0, -100), 100)
            case .clarity:
                return min(max((grade.basic.contrast + grade.basic.dehaze) * 0.5, -100), 100)
            case .warmth:
                return grade.basic.temperature
            case .vibrance:
                return grade.basic.vibrance
            case .cinemaMood:
                return grade.effects.bloom
            }
        }

        func apply(_ newValue: Double, to grade: inout MobileGradeConfiguration) {
            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
            switch self {
            case .brightness:
                grade.basic.exposure = (clamped / 100.0) * 2.0
            case .clarity:
                grade.basic.contrast = clamped * 0.72
                grade.basic.dehaze = clamped * 0.45
            case .warmth:
                grade.basic.temperature = clamped
            case .vibrance:
                grade.basic.vibrance = clamped
            case .cinemaMood:
                grade.effects.bloom = clamped
                grade.effects.grain = clamped * 0.25
            }
        }

        func formattedValue(_ v: Double) -> String {
            let rounded = Int(v.rounded())
            if self == .cinemaMood {
                return "\(rounded)"
            }
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        }
    }

    private struct QuickSceneOption: Identifiable {
        let id: UUID
        let title: String
        let subtitle: String
        let icon: String
    }

    private static let quickScenes: [QuickSceneOption] = [
        QuickSceneOption(
            id: VideoFilmLookPreset.naturalEditorialID,
            title: "自然通透",
            subtitle: "日常 Vlog",
            icon: "sun.max"
        ),
        QuickSceneOption(
            id: VideoFilmLookPreset.kodak2383ID,
            title: "温暖电影",
            subtitle: "胶片质感",
            icon: "film"
        ),
        QuickSceneOption(
            id: VideoFilmLookPreset.night800TID,
            title: "夜景氛围",
            subtitle: "城市霓虹",
            icon: "moon.stars"
        )
    ]

    @State private var activeTab: Tab = .smartGrade
    @State private var selectedTune: BeginnerVideoTuneControl = .brightness
    @Namespace private var tabNamespace

    private var isEnabled: Bool {
        viewModel.hasPlayableVideo
    }

    private var hasAnyVideoAdjustment: Bool {
        !viewModel.grade.basic.isDefault
            || viewModel.grade.effects.bloom > 0.01
            || viewModel.grade.effects.grain > 0.01
    }

    var body: some View {
        VStack(spacing: 10) {
            Group {
                switch activeTab {
                case .smartGrade:
                    smartGradePanel
                case .filters:
                    filtersPanel
                case .tune:
                    tunePanel
                case .trim:
                    trimPanel
                }
            }
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1.0 : 0.45)

            Divider()
                .overlay(VeyoTheme.border.opacity(0.65))

            // 4 intuitive tabs
            HStack(spacing: 6) {
                ForEach(Tab.allCases) { tab in
                    let isSelected = activeTab == tab
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.developPanelSpring) {
                            activeTab = tab
                        }
                        if tab == .filters {
                            viewModel.generateVideoFilterThumbnailsIfNeeded()
                        } else if tab == .trim {
                            viewModel.ensureVideoTrimFilmstripLoaded()
                        }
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
                                    .matchedGeometryEffect(id: "beginnerVideoTabPill", in: tabNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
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
        .onAppear {
            viewModel.generateVideoFilterThumbnailsIfNeeded()
        }
    }

    // MARK: - Tab 1: 智能调色

    private var smartGradePanel: some View {
        VStack(spacing: 10) {
            // Prominent AI Smart Grade CTA + Log auto-restore badge
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.openVideoSmartGradeSheet()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 14, weight: .bold))
                        Text("AI 智能调色")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                if viewModel.grade.inputProfile != .off {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeyoTheme.accent)
                        Text("已还原 \(viewModel.grade.inputProfile.shortLabel)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 10)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(VeyoTheme.border, lineWidth: 1)
                    )
                }
            }

            // 3 curated quick-scene looks
            HStack(spacing: 8) {
                ForEach(Self.quickScenes) { option in
                    let isSelected = viewModel.activeVideoFilmLookID == option.id
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if isSelected {
                            viewModel.clearVideoFilmLook()
                        } else if let preset = VideoFilmLookPreset.builtInPresets.first(where: { $0.id == option.id }) {
                            viewModel.applyVideoFilmLook(preset)
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: option.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.accent)
                            Text(option.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textPrimary)
                                .lineLimit(1)
                            Text(option.subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(isSelected ? VeyoTheme.onActivePill.opacity(0.8) : VeyoTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isSelected ? VeyoTheme.activePill : VeyoTheme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Tab 2: 滤镜

    private var filtersPanel: some View {
        let activeID = viewModel.activeVideoFilmLookID
        let hasActiveLook = activeID != nil
        let intensityPercent = Int((viewModel.videoFilmLookIntensity * 100.0).rounded())
        let thumbs = viewModel.videoFilterThumbnails

        return VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    videoFilterCard(
                        title: "原片",
                        thumbnail: thumbs["none"],
                        isSelected: activeID == nil
                    ) {
                        viewModel.clearVideoFilmLook()
                    }

                    ForEach(VideoFilmLookPreset.builtInPresets) { preset in
                        videoFilterCard(
                            title: preset.name,
                            thumbnail: thumbs[preset.id.uuidString],
                            isSelected: activeID == preset.id
                        ) {
                            viewModel.applyVideoFilmLook(preset)
                        }
                    }

                    ForEach(viewModel.userVideoPresets) { preset in
                        videoFilterCard(
                            title: preset.name,
                            thumbnail: thumbs[preset.id.uuidString],
                            isSelected: activeID == preset.id
                        ) {
                            viewModel.applyVideoFilmLook(preset)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if hasActiveLook {
                HStack(spacing: 10) {
                    Text("滤镜强度")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)

                    VeyoPrecisionSlider(
                        value: Binding(
                            get: { viewModel.videoFilmLookIntensity },
                            set: { viewModel.updateVideoFilmLookIntensity($0) }
                        ),
                        range: 0.0...1.0,
                        step: 0.01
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

    // MARK: - Tab 3: 微调

    private var tunePanel: some View {
        let currentVal = selectedTune.value(from: viewModel.grade)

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
                    viewModel.resetBeginnerVideoAdjustments()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(hasAnyVideoAdjustment ? VeyoTheme.destructive : VeyoTheme.textMuted)
                .disabled(!hasAnyVideoAdjustment)
                .padding(.leading, 6)
            }

            VeyoPrecisionSlider(
                value: Binding(
                    get: { selectedTune.value(from: viewModel.grade) },
                    set: { newVal in
                        viewModel.updateBeginnerVideoGrade { grade in
                            selectedTune.apply(newVal, to: &grade)
                        }
                    }
                ),
                range: selectedTune.range,
                step: 1.0,
                onEditingChanged: { editing in
                    if !editing { viewModel.commitBeginnerVideoGrade() }
                }
            )

            HStack(spacing: 8) {
                ForEach(BeginnerVideoTuneControl.allCases) { item in
                    let isSelected = selectedTune == item
                    let itemVal = item.value(from: viewModel.grade)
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
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .background(
                            isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Tab 4: 剪辑

    private var trimPanel: some View {
        let total = max(0.1, viewModel.durationSeconds)
        let trimStart = min(max(viewModel.grade.trimRange.startSeconds, 0), total)
        let trimEnd = min(max(viewModel.grade.trimRange.endSeconds ?? total, trimStart), total)
        let trimmedDuration = max(0, trimEnd - trimStart)
        let isTrimmed = viewModel.grade.trimRange.isTrimmed(forDuration: total)

        return VStack(spacing: 10) {
            HStack {
                Label(
                    String(format: "保留时长 %.1fs（%.1fs → %.1fs）", trimmedDuration, trimStart, trimEnd),
                    systemImage: "scissors"
                )
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)

                Spacer()

                if isTrimmed {
                    Button("恢复全片") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.resetVideoTrimRange()
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.destructive)
                }
            }

            // Simple filmstrip visual preview
            if !viewModel.videoTrimFilmstrip.isEmpty {
                GeometryReader { geo in
                    let startFrac = CGFloat(trimStart / total)
                    let endFrac = CGFloat(trimEnd / total)
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(Array(viewModel.videoTrimFilmstrip.enumerated()), id: \.offset) { _, img in
                                Image(uiImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .clipped()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        // Dimmed trimmed-out areas
                        Color.black.opacity(0.6)
                            .frame(width: max(0, geo.size.width * startFrac))
                        Color.black.opacity(0.6)
                            .frame(width: max(0, geo.size.width * (1.0 - endFrac)))
                            .offset(x: geo.size.width * endFrac)

                        // Active range border
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(VeyoTheme.accent, lineWidth: 2)
                            .frame(width: max(4, geo.size.width * (endFrac - startFrac)))
                            .offset(x: geo.size.width * startFrac)
                    }
                }
                .frame(height: 36)
            }

            // One-tap cut buttons + prominent export button
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.setVideoTrimStartToCurrentTime()
                } label: {
                    Label("设为开头", systemImage: "arrow.right.to.line")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.setVideoTrimEndToCurrentTime()
                } label: {
                    Label("设为结尾", systemImage: "arrow.left.to.line")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.prepareExportSheet()
                } label: {
                    Label("一键导出", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canExport)
            }
        }
    }

    // MARK: - Filter Thumbnail Card

    private func videoFilterCard(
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
