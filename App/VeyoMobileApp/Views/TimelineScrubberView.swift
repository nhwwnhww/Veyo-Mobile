import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoVideoEngine

struct TimelineScrubberView: View {
    let isPlaying: Bool
    let canPlay: Bool
    let currentTime: Double
    let duration: Double
    let fps: Double
    let onTogglePlay: () -> Void
    let onScrubStart: () -> Void
    let onScrubChange: (Double) -> Void
    let onScrubEnd: (Double) -> Void

    @State private var localValue: Double = 0
    @State private var isDragging = false

    private var sliderMax: Double {
        max(0.01, duration)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Button {
                    onTogglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(canPlay ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 36, height: 36)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .disabled(!canPlay)

                VeyoPrecisionSlider(
                    value: Binding(
                        get: { isDragging ? localValue : min(currentTime, sliderMax) },
                        set: { newVal in
                            localValue = newVal
                            onScrubChange(newVal)
                        }
                    ),
                    range: 0...sliderMax,
                    showsTicks: false,
                    onEditingChanged: { editing in
                        if editing {
                            isDragging = true
                            localValue = min(currentTime, sliderMax)
                            onScrubStart()
                        } else {
                            isDragging = false
                            onScrubEnd(localValue)
                        }
                    }
                )
                .disabled(!canPlay || duration <= 0)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(VideoClipMetadata.formatTimecode(
                        seconds: isDragging ? localValue : currentTime,
                        fps: fps
                    ))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)

                    Text(VideoClipMetadata.formatDuration(duration))
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textSecondary.opacity(0.75))
                }
                .frame(minWidth: 74, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Zoomable Multi-Clip Color-Grading Timeline (Video Develop)

struct DevelopZoomableTimelineView: View {
    @Bindable var viewModel: DarkroomViewModel

    @State private var pixelsPerSecond: CGFloat = 52
    @State private var pinchBasePPS: CGFloat = 52
    @State private var isGlobalOverview: Bool = false
    @State private var scrollPosition = ScrollPosition(x: 0)
    @State private var isUserDragging: Bool = false
    @State private var isProgrammaticScroll: Bool = false
    @State private var viewportWidth: CGFloat = 340
    @State private var lastHighlightedClipID: UUID? = nil
    @State private var pendingCrossedClip: (clip: WorkspaceTimelineClip, sourceTime: Double)? = nil
    @State private var hasAutoFittedInitialClip: Bool = false

    private let trackHeight: CGFloat = 44

    /// Uses the project's full multi-clip Workspace sequence when available;
    /// otherwise wraps the active standalone clip so single clips also get a rich zoomable filmstrip.
    private var timelineSequence: WorkspaceTimelineSequence {
        if !viewModel.workspaceTimeline.clips.isEmpty {
            return viewModel.workspaceTimeline
        }
        if let clipID = viewModel.selectedClipID {
            let dur = max(0.5, viewModel.durationSeconds)
            return WorkspaceTimelineSequence(clips: [
                WorkspaceTimelineClip(
                    id: clipID,
                    mediaItemID: clipID,
                    sourceStartSeconds: 0,
                    sourceEndSeconds: dur
                )
            ])
        }
        return .empty
    }

    private var isMultiClipSequence: Bool {
        timelineSequence.clips.count > 1
    }

    private var activeTimelineClipIndex: Int? {
        let clips = timelineSequence.clips
        guard !clips.isEmpty else { return nil }
        if let wsID = viewModel.selectedWorkspaceClipID,
           let idx = clips.firstIndex(where: { $0.id == wsID && $0.mediaItemID == viewModel.selectedClipID }) {
            return idx
        }
        if let mediaID = viewModel.selectedClipID,
           let idx = clips.firstIndex(where: { $0.mediaItemID == mediaID }) {
            return idx
        }
        return 0
    }

    private var activeTimelineClip: WorkspaceTimelineClip? {
        guard let idx = activeTimelineClipIndex, idx < timelineSequence.clips.count else { return nil }
        return timelineSequence.clips[idx]
    }

    /// Maps the current Develop playhead (`viewModel.currentTimeSeconds`) onto the unified sequence timeline.
    private var currentSequenceSeconds: Double {
        guard let clip = activeTimelineClip,
              let clipStart = timelineSequence.startTime(for: clip.id) else {
            return min(max(0, viewModel.currentTimeSeconds), max(0.01, timelineSequence.totalDurationSeconds))
        }
        let localSourceOffset = max(0, viewModel.currentTimeSeconds - clip.sourceStartSeconds)
        let localTimelineOffset = min(localSourceOffset / max(0.25, clip.speed), clip.timelineDurationSeconds)
        return clipStart + localTimelineOffset
    }

    private var minPPS: CGFloat {
        let total = max(0.5, timelineSequence.totalDurationSeconds)
        return max(6, min(28, (viewportWidth * 0.84) / CGFloat(total)))
    }

    private var maxPPS: CGFloat {
        240
    }

    private func fitActiveClipPPS(for width: CGFloat) -> CGFloat {
        let safeW = max(120, width)
        let activeDur = max(0.5, activeTimelineClip?.timelineDurationSeconds ?? max(1.0, viewModel.durationSeconds))
        let target = (safeW * 0.86) / CGFloat(activeDur)
        return min(max(target, minPPS), maxPPS)
    }

    private func fitGlobalSequencePPS(for width: CGFloat) -> CGFloat {
        let safeW = max(120, width)
        let totalDur = max(0.5, timelineSequence.totalDurationSeconds)
        let target = (safeW * 0.88) / CGFloat(totalDur)
        return min(max(target, minPPS), maxPPS)
    }

    var body: some View {
        VStack(spacing: 6) {
            // Compact Top Row: Play/Pause + Clip Index Badge + Focus/Global Toggle + Timecode
            HStack(spacing: 10) {
                Button {
                    viewModel.togglePlayPause()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(viewModel.hasPlayableVideo ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 32, height: 28)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.hasPlayableVideo)

                if let idx = activeTimelineClipIndex, isMultiClipSequence {
                    Text("片段 \(idx + 1)/\(timelineSequence.clips.count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                }

                if isMultiClipSequence {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        toggleZoomOverviewMode()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isGlobalOverview ? "arrow.up.left.and.arrow.down.right" : "rectangle.compress.vertical")
                                .font(.system(size: 10, weight: .semibold))
                            Text(isGlobalOverview ? "聚焦当前" : "全局时间线")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Text(VideoClipMetadata.formatTimecode(
                        seconds: viewModel.currentTimeSeconds,
                        fps: viewModel.metadata?.nominalFrameRate ?? 24.0
                    ))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)

                    Text("/")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(VeyoTheme.textMuted)

                    Text(VideoClipMetadata.formatDuration(viewModel.durationSeconds))
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textSecondary.opacity(0.8))
                }
            }
            .padding(.horizontal, 14)

            // Zoomable Filmstrip Track with Fixed-Center White Playhead
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let halfWidth = width * 0.5

                ZStack {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(timelineSequence.clips.enumerated()), id: \.element.id) { index, clip in
                                let clipWidth = max(24, CGFloat(clip.timelineDurationSeconds) * pixelsPerSecond)
                                let isActive = (lastHighlightedClipID ?? activeTimelineClip?.id) == clip.id
                                developClipTile(
                                    clip: clip,
                                    index: index,
                                    width: clipWidth,
                                    isActive: isActive
                                )
                                .onTapGesture {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    if clip.mediaItemID != viewModel.selectedClipID || clip.id != activeTimelineClip?.id {
                                        viewModel.switchDevelopToWorkspaceClip(clip, targetSourceTime: clip.sourceStartSeconds)
                                    } else if isGlobalOverview {
                                        toggleZoomOverviewMode()
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, halfWidth)
                        .frame(height: trackHeight)
                    }
                    .scrollPosition($scrollPosition)
                    .onScrollPhaseChange { _, newPhase in
                        switch newPhase {
                        case .interacting:
                            if !isUserDragging {
                                isUserDragging = true
                                viewModel.beginScrubbing()
                            }
                        case .idle:
                            if isUserDragging {
                                isUserDragging = false
                                commitPendingClipSwitchOrEndScrub()
                            }
                        default:
                            break
                        }
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        geometry.contentOffset.x + geometry.contentInsets.leading
                    } action: { _, offsetX in
                        guard isUserDragging, !isProgrammaticScroll else { return }
                        handleScrollOffsetChange(offsetX)
                    }
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                let next = min(max(pinchBasePPS * value, minPPS), maxPPS)
                                pixelsPerSecond = next
                                isGlobalOverview = next <= fitGlobalSequencePPS(for: width) * 1.18
                                syncScrollToSequenceSeconds(currentSequenceSeconds, animated: false)
                            }
                            .onEnded { _ in
                                pinchBasePPS = pixelsPerSecond
                            }
                    )

                    // Fixed-Center Playhead
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: trackHeight + 8)
                        .shadow(color: .black.opacity(0.65), radius: 2)
                        .allowsHitTesting(false)
                }
                .onAppear {
                    viewportWidth = width
                    viewModel.ensureDevelopTimelineFilmstripsLoaded()
                    if !hasAutoFittedInitialClip {
                        hasAutoFittedInitialClip = true
                        autoFitActiveClip(width: width, animated: false)
                    } else {
                        syncScrollToSequenceSeconds(currentSequenceSeconds, animated: false)
                    }
                }
                .onChange(of: width) { _, newW in
                    viewportWidth = newW
                }
                .onChange(of: viewModel.selectedClipID) { _, _ in
                    lastHighlightedClipID = activeTimelineClip?.id
                    pendingCrossedClip = nil
                    if !isGlobalOverview {
                        autoFitActiveClip(width: viewportWidth, animated: true)
                    } else {
                        syncScrollToSequenceSeconds(currentSequenceSeconds, animated: true)
                    }
                }
                .onChange(of: viewModel.currentTimeSeconds) { _, _ in
                    guard !isUserDragging else { return }
                    syncScrollToSequenceSeconds(currentSequenceSeconds, animated: false)
                }
            }
            .frame(height: trackHeight + 10)
            .background(VeyoTheme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(VeyoTheme.border.opacity(0.8), lineWidth: 1)
            )
            .padding(.horizontal, 12)
        }
    }

    private func developClipTile(
        clip: WorkspaceTimelineClip,
        index: Int,
        width: CGFloat,
        isActive: Bool
    ) -> some View {
        let frames: [UIImage] = {
            if let wsFrames = viewModel.workspaceFilmstrips[clip.mediaItemID], !wsFrames.isEmpty {
                return wsFrames
            }
            if clip.mediaItemID == viewModel.selectedClipID && !viewModel.videoTrimFilmstrip.isEmpty {
                return viewModel.videoTrimFilmstrip
            }
            if let thumb = viewModel.thumbnails[clip.mediaItemID] {
                return [thumb]
            }
            return []
        }()
        let tileCount = max(1, Int(ceil(width / 38)))
        let isGraded = viewModel.mediaItems.first(where: { $0.id == clip.mediaItemID })
            .map { viewModel.isWorkspaceItemEdited($0) } ?? false

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(0..<tileCount, id: \.self) { idx in
                    if !frames.isEmpty {
                        let mapped = min(frames.count - 1, (idx * frames.count) / tileCount)
                        Image(uiImage: frames[mapped])
                            .resizable()
                            .scaledToFill()
                            .frame(width: width / CGFloat(tileCount), height: trackHeight)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(VeyoTheme.controlSurface)
                            .frame(width: width / CGFloat(tileCount), height: trackHeight)
                    }
                }
            }
            .frame(width: width, height: trackHeight)
            .opacity(isActive ? 1.0 : 0.62)

            // Compact Clip Index & Graded Dot Badge
            if width >= 34 {
                HStack(spacing: 3) {
                    Text("#\(index + 1)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                    if isGraded {
                        Circle()
                            .fill(VeyoTheme.accent)
                            .frame(width: 5, height: 5)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.62), in: Capsule())
                .padding(4)
            }
        }
        .frame(width: width, height: trackHeight)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isActive ? VeyoTheme.accent : VeyoTheme.border.opacity(0.65), lineWidth: isActive ? 2 : 1)
        )
    }

    private func toggleZoomOverviewMode() {
        isGlobalOverview.toggle()
        let nextPPS = isGlobalOverview
            ? fitGlobalSequencePPS(for: viewportWidth)
            : fitActiveClipPPS(for: viewportWidth)
        withAnimation(.developPanelSpring) {
            pixelsPerSecond = nextPPS
            pinchBasePPS = nextPPS
        }
        syncScrollToSequenceSeconds(currentSequenceSeconds, animated: true)
    }

    private func autoFitActiveClip(width: CGFloat, animated: Bool) {
        let targetPPS = fitActiveClipPPS(for: width)
        isGlobalOverview = false
        pixelsPerSecond = targetPPS
        pinchBasePPS = targetPPS
        syncScrollToSequenceSeconds(currentSequenceSeconds, animated: animated)
    }

    private func syncScrollToSequenceSeconds(_ seconds: Double, animated: Bool) {
        let targetX = max(0, CGFloat(seconds) * pixelsPerSecond)
        isProgrammaticScroll = true
        if animated {
            withAnimation(.easeOut(duration: 0.22)) {
                scrollPosition.scrollTo(x: targetX)
            }
        } else {
            scrollPosition.scrollTo(x: targetX)
        }
        DispatchQueue.main.async {
            isProgrammaticScroll = false
        }
    }

    private func handleScrollOffsetChange(_ offsetX: CGFloat) {
        let total = max(0.01, timelineSequence.totalDurationSeconds)
        let seqSec = min(max(0, Double(offsetX / max(1, pixelsPerSecond))), total)
        guard let hit = timelineSequence.hitTest(timelineSeconds: seqSec) else { return }

        if hit.clip.id != lastHighlightedClipID {
            lastHighlightedClipID = hit.clip.id
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        if hit.clip.mediaItemID == viewModel.selectedClipID {
            pendingCrossedClip = nil
            viewModel.scrub(to: hit.sourceTimeSeconds)
        } else {
            pendingCrossedClip = (hit.clip, hit.sourceTimeSeconds)
        }
    }

    private func commitPendingClipSwitchOrEndScrub() {
        if let pending = pendingCrossedClip {
            pendingCrossedClip = nil
            viewModel.switchDevelopToWorkspaceClip(pending.clip, targetSourceTime: pending.sourceTime)
        } else {
            viewModel.endScrubbing(at: viewModel.currentTimeSeconds)
        }
    }
}

// MARK: - Portrait Multi-Clip Timeline Editor (Workspace)

struct WorkspaceTimelineView: View {
    @Bindable var viewModel: DarkroomViewModel

    @State private var pixelsPerSecond: CGFloat = 68
    @State private var basePixelsPerSecond: CGFloat = 68
    @State private var activeInlineTool: WorkspaceInlineTool? = nil
    @State private var trimAnchorStart: Double? = nil
    @State private var trimAnchorEnd: Double? = nil
    @State private var audioTrimAnchorStart: Double? = nil
    @State private var audioTrimAnchorEnd: Double? = nil
    @State private var audioTrimAnchorTimelineStart: Double? = nil
    @State private var hasCommittedTrimUndo: Bool = false
    @State private var lastBeatSnapTimelineTime: Double? = nil
    @State private var scrollPosition = ScrollPosition(x: 0)
    @State private var isUserScrollingTimeline: Bool = false
    @State private var isProgrammaticScroll: Bool = false
    @State private var lastCrossedClipID: UUID? = nil
    @State private var isLandscapePreviewFullscreen: Bool = false
    @AppStorage("veyo.landscape.workspace.topRatio") private var landscapeTopHeightRatio: Double = 0.56
    @AppStorage("veyo.landscape.workspace.rightRatio") private var landscapeRightWidthRatio: Double = 0.38

    private enum WorkspaceInlineTool: Equatable {
        case speed
        case volume
        case duration
        case audioVolume
        case audioFade
    }

    private let trackHeight: CGFloat = 56
    private let audioTrackHeight: CGFloat = 38
    private let rulerHeight: CGFloat = 24

    var body: some View {
        let isEditingTransition = viewModel.activeTransitionEditClipID != nil
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            Group {
                if isLandscape && isLandscapePreviewFullscreen {
                    landscapeFullscreenMonitor
                } else if isLandscape {
                    landscapeStudioLayout(geo: geo, isEditingTransition: isEditingTransition)
                } else {
                    VStack(spacing: 0) {
                        monitorSection()
                            .frame(maxWidth: .infinity)
                            .frame(maxHeight: .infinity)

                        transportBar(isLandscape: false)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                        if isEditingTransition {
                            WorkspaceTransitionDockView(viewModel: viewModel)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else {
                            timelineCanvas
                                .frame(height: viewModel.workspaceTimeline.textOverlays.isEmpty ? 164 : 200)

                            if let tool = activeInlineTool {
                                if let audioClip = viewModel.selectedWorkspaceAudioClip,
                                   (tool == .audioVolume || tool == .audioFade) {
                                    audioInlineToolBar(tool: tool, clip: audioClip)
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                } else if let clip = viewModel.selectedWorkspaceClip,
                                          (tool == .speed || tool == .volume || tool == .duration) {
                                    inlineToolBar(tool: tool, clip: clip)
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                            }

                            bottomActionToolbar
                                .padding(.top, 8)
                                .padding(.bottom, 10)
                                .background(VeyoTheme.surface.opacity(0.95))
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onChange(of: isLandscape) { _, landscape in
                if !landscape && isLandscapePreviewFullscreen {
                    isLandscapePreviewFullscreen = false
                }
            }
        }
        .animation(.developPanelSpring, value: isEditingTransition)
        .animation(.easeInOut(duration: 0.2), value: isLandscapePreviewFullscreen)
        .background(VeyoTheme.canvas)
        .sheet(isPresented: $viewModel.isShowingWorkspaceTextSheet) {
            WorkspaceTextEditorSheet(viewModel: viewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            viewModel.prepareWorkspaceOnEnter()
        }
        .onDisappear {
            viewModel.pauseWorkspacePlayback()
            if viewModel.activeTransitionEditClipID != nil {
                viewModel.cancelWorkspaceTransitionEdit()
            }
        }
    }

    // MARK: - Top Preview Monitor

    private func monitorSection(showsTopBadge: Bool = true) -> some View {
        ZStack {
            Color.black

            if viewModel.workspaceTimeline.clips.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("多片段时间线工作区")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("将相册中的视频或图片添加到时间线，自由剪辑、调整时长、变速与拼接导出")
                        .font(.system(size: 12))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button {
                        viewModel.isReplacingWorkspaceClip = false
                        viewModel.isShowingWorkspaceAddSheet = true
                    } label: {
                        Label("添加素材", systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                }
            } else {
                ZStack {
                    if let renderer = viewModel.renderer {
                        MetalPreviewView(renderer: renderer)
                            .opacity((viewModel.workspaceActivePhotoImage == nil && viewModel.workspaceTransitionPreviewImage == nil) ? 1 : 0)
                    }
                    if let photoImg = viewModel.workspaceActivePhotoImage,
                       viewModel.workspaceTransitionPreviewImage == nil {
                        Image(uiImage: photoImg)
                            .resizable()
                            .scaledToFit()
                    }
                    if let transitionImg = viewModel.workspaceTransitionPreviewImage {
                        Image(uiImage: transitionImg)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.toggleWorkspacePlayback()
                }
                .overlay {
                    if !viewModel.activeWorkspaceTextOverlays.isEmpty {
                        GeometryReader { monitorGeo in
                            let h = max(1, monitorGeo.size.height)
                            let scale = h / 1080.0
                            ZStack {
                                ForEach(viewModel.activeWorkspaceTextOverlays) { item in
                                    let isSelected = viewModel.selectedWorkspaceTextID == item.id
                                    Text(item.text)
                                        .font(.system(size: max(11, CGFloat(item.fontSize) * scale), weight: .semibold))
                                        .foregroundStyle(workspaceHexColor(item.colorHex))
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, item.hasBackground ? 10 : 4)
                                        .padding(.vertical, item.hasBackground ? 5 : 2)
                                        .background(
                                            item.hasBackground
                                                ? Color.black.opacity(0.58)
                                                : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(isSelected ? Color.purple : Color.clear, lineWidth: 1.5)
                                        )
                                        .shadow(color: item.hasBackground ? .clear : .black.opacity(0.8), radius: 3, y: 1)
                                        .position(x: monitorGeo.size.width * 0.5, y: h * CGFloat(item.normalizedY))
                                        .onTapGesture {
                                            viewModel.selectWorkspaceTextOverlay(item.id)
                                            viewModel.isShowingWorkspaceTextSheet = true
                                        }
                                }
                            }
                        }
                    }
                }
            }

            // Subtle active clip badge
            if showsTopBadge,
               let hit = viewModel.workspaceTimeline.hitTest(timelineSeconds: viewModel.workspacePlayheadSeconds),
               let item = viewModel.workspaceMediaItem(for: hit.clip) {
                VStack {
                    HStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(viewModel.isWorkspaceItemEdited(item) ? VeyoTheme.accent : VeyoTheme.textMuted)
                                .frame(width: 6, height: 6)
                            Text(item.filename)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .lineLimit(1)
                            if item.assetType == .photo {
                                Text("照片")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                            } else if abs(hit.clip.speed - 1.0) > 0.01 {
                                Text(String(format: "%.2gx", hit.clip.speed))
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(VeyoTheme.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: Capsule())
                        Spacer()
                    }
                    .padding(12)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border.opacity(0.6), lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    // MARK: - Landscape Studio & Fullscreen Preview Layouts

    private var landscapeFullscreenMonitor: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            monitorSection()
                .padding(.horizontal, -12)
                .padding(.top, -6)

            VStack {
                HStack {
                    Spacer()
                    Button {
                        isLandscapePreviewFullscreen = false
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.62), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                Spacer()

                HStack(spacing: 12) {
                    Button {
                        viewModel.toggleWorkspacePlayback()
                    } label: {
                        Image(systemName: viewModel.isWorkspacePlaying ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(width: 32, height: 32)
                            .background(VeyoTheme.accent, in: Circle())
                    }
                    .buttonStyle(.plain)

                    VeyoPrecisionSlider(
                        value: Binding(
                            get: { min(max(0, viewModel.workspacePlayheadSeconds), max(viewModel.workspaceTotalDuration, 0.01)) },
                            set: { viewModel.seekWorkspace(to: $0, accurate: false) }
                        ),
                        range: 0...max(viewModel.workspaceTotalDuration, 0.01),
                        showsTicks: false,
                        onEditingChanged: { editing in
                            if editing {
                                viewModel.pauseWorkspacePlayback()
                            } else {
                                viewModel.seekWorkspace(to: viewModel.workspacePlayheadSeconds, accurate: true)
                            }
                        }
                    )

                    Text("\(formatMMSS(viewModel.workspacePlayheadSeconds)) / \(formatMMSS(viewModel.workspaceTotalDuration))")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.68), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
        }
    }

    private func landscapeStudioLayout(geo: GeometryProxy, isEditingTransition: Bool) -> some View {
        let timelineMinHeight: CGFloat = viewModel.workspaceTimeline.textOverlays.isEmpty ? 64 : 84
        let verticalSpan = max(240, geo.size.height - 4 - 12)
        let minTopRatio = Double(min(136 / verticalSpan, 0.45))
        let maxTopRatio = Double(max(minTopRatio, min(0.84, (verticalSpan - timelineMinHeight) / verticalSpan)))
        let clampedTopRatio = min(max(landscapeTopHeightRatio, minTopRatio), maxTopRatio)
        let topHeight = verticalSpan * CGFloat(clampedTopRatio)

        let horizontalSpan = max(240, geo.size.width - 12 - 12)
        let minRightRatio = Double(min(200 / horizontalSpan, 0.40))
        let maxRightRatio = Double(max(minRightRatio, min(0.56, (horizontalSpan - 220) / horizontalSpan)))
        let clampedRightRatio = min(max(landscapeRightWidthRatio, minRightRatio), maxRightRatio)
        let rightWidth = horizontalSpan * CGFloat(clampedRightRatio)

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                monitorSection(showsTopBadge: false)
                    .padding(.horizontal, -12)
                    .padding(.top, -6)
                    .overlay(alignment: .top) {
                        landscapeMonitorTopHUD
                            .padding(.horizontal, 8)
                            .padding(.top, 6)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !viewModel.workspaceTimeline.clips.isEmpty {
                            Button {
                                isLandscapePreviewFullscreen = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 8)
                            .padding(.bottom, 8)
                            .accessibilityLabel("横屏全屏预览")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                LandscapeSplitHandle(
                    axis: .vertical,
                    ratio: $landscapeRightWidthRatio,
                    defaultRatio: 0.36,
                    range: minRightRatio...maxRightRatio,
                    totalSpan: horizontalSpan,
                    inverted: true,
                    coordinateSpaceName: "workspaceLandscapeHorizontalSplit"
                )
                .zIndex(20)

                landscapeRightInspectorPanel(rightWidth: rightWidth)
            }
            .coordinateSpace(name: "workspaceLandscapeHorizontalSplit")
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .frame(height: topHeight)

            LandscapeSplitHandle(
                axis: .horizontal,
                ratio: $landscapeTopHeightRatio,
                defaultRatio: 0.56,
                range: minTopRatio...maxTopRatio,
                totalSpan: verticalSpan,
                inverted: false,
                coordinateSpaceName: "workspaceLandscapeVerticalSplit"
            )
            .padding(.horizontal, 6)
            .zIndex(20)

            if isEditingTransition {
                WorkspaceTransitionDockView(viewModel: viewModel)
                    .frame(maxHeight: .infinity)
            } else {
                timelineCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(name: "workspaceLandscapeVerticalSplit")
    }

    /// Unified floating glass top HUD overlaid on the landscape Workspace monitor,
    /// matching Photo & Video Develop's top-left 4-tab switcher, center info pill, and top-right rotate + export actions.
    private var landscapeMonitorTopHUD: some View {
        HStack(spacing: 6) {
            DevelopLandscapeTabSwitcher(
                activeTab: viewModel.activeTab,
                availableTabs: viewModel.availableWorkspaceTabs,
                onSelect: { viewModel.switchTab(to: $0) }
            )

            if let hit = viewModel.workspaceTimeline.hitTest(timelineSeconds: viewModel.workspacePlayheadSeconds),
               let item = viewModel.workspaceMediaItem(for: hit.clip) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(viewModel.isWorkspaceItemEdited(item) ? VeyoTheme.accent : VeyoTheme.textMuted)
                        .frame(width: 5.5, height: 5.5)
                    Text(item.filename)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.assetType == .photo {
                        Text("照片")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(VeyoTheme.accent)
                            .fixedSize()
                    } else if abs(hit.clip.speed - 1.0) > 0.01 {
                        Text(String(format: "%.2gx", hit.clip.speed))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.accent)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                .layoutPriority(-1)
            }

            Spacer(minLength: 4)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                OrientationManager.shared.toggleManualLandscape(currentlyLandscape: true)
            } label: {
                Image(systemName: "rectangle.portrait.rotate")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                    .frame(width: 28, height: 28)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换竖屏")

            if viewModel.canExport {
                Button {
                    viewModel.prepareExportSheet()
                } label: {
                    Text("导出")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Redesigned right-side studio panel freed from navigation chrome:
    /// Contextual selection strip + spacious adaptive tool grid on top,
    /// with the transport & history bar docked at the bottom right above the timeline for natural thumb reach.
    private func landscapeRightInspectorPanel(rightWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Contextual Selection Strip (Clip / Audio / Text mode) + Quick Add / Done
            landscapeSelectionHeaderStrip
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)

            // Main Tool Grid or Active Inline Parameter Bar
            Group {
                if let tool = activeInlineTool {
                    if let audioClip = viewModel.selectedWorkspaceAudioClip,
                       (tool == .audioVolume || tool == .audioFade) {
                        audioInlineToolBar(tool: tool, clip: audioClip)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else if let clip = viewModel.selectedWorkspaceClip,
                              (tool == .speed || tool == .volume || tool == .duration) {
                        inlineToolBar(tool: tool, clip: clip)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        landscapeActionGrid(panelWidth: rightWidth)
                            .frame(maxHeight: .infinity)
                    }
                } else {
                    landscapeActionGrid(panelWidth: rightWidth)
                        .frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)

            Rectangle()
                .fill(VeyoTheme.border.opacity(0.65))
                .frame(height: 0.75)

            // Sticky Bottom Studio Transport & History Footer (docked above timeline)
            landscapeRightTransportHeader
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
        }
        .frame(width: rightWidth)
        .frame(maxHeight: .infinity)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var landscapeRightTransportHeader: some View {
        let isEditingTransition = viewModel.activeTransitionEditClipID != nil
        return HStack(spacing: 6) {
            HStack(spacing: 5) {
                if !isEditingTransition {
                    Button {
                        viewModel.undoWorkspaceEdit()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(viewModel.canUndoWorkspace ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: 26, height: 26)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canUndoWorkspace)

                    Button {
                        viewModel.redoWorkspaceEdit()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(viewModel.canRedoWorkspace ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: 26, height: 26)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canRedoWorkspace)
                }
            }

            Spacer(minLength: 4)

            Button {
                viewModel.toggleWorkspacePlayback()
            } label: {
                Image(systemName: viewModel.isWorkspacePlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(viewModel.workspaceTimeline.clips.isEmpty ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                    .frame(width: 34, height: 26)
                    .background(
                        viewModel.workspaceTimeline.clips.isEmpty ? VeyoTheme.controlSurface : VeyoTheme.accent,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.workspaceTimeline.clips.isEmpty)

            Spacer(minLength: 4)

            Text("\(formatMMSS(viewModel.workspacePlayheadSeconds)) / \(formatMMSS(viewModel.workspaceTotalDuration))")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(VeyoTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var landscapeSelectionHeaderStrip: some View {
        let status: (color: Color, label: String, detail: String?) = {
            if let textItem = viewModel.selectedWorkspaceTextItem {
                return (.purple, "字幕轨", textItem.text)
            }
            if let audioClip = viewModel.selectedWorkspaceAudioClip {
                return (.teal, "音频轨", audioClip.title)
            }
            if let clip = viewModel.selectedWorkspaceClip {
                let idx = viewModel.workspaceTimeline.clips.firstIndex(where: { $0.id == clip.id }).map { $0 + 1 }
                let total = viewModel.workspaceTimeline.clips.count
                let isPhoto = viewModel.isWorkspaceClipPhoto(clip)
                let indexTag = idx.map { "#\($0)/\(total) · " } ?? ""
                let durTag = String(format: "%.1fs", clip.timelineDurationSeconds)
                return (VeyoTheme.accent, isPhoto ? "照片片段" : "视频片段", "\(indexTag)\(durTag)")
            }
            return (VeyoTheme.textMuted, "时间线工具", "\(viewModel.workspaceTimeline.clips.count) 片段")
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(status.color)
                .frame(width: 6, height: 6)
            Text(status.label)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(VeyoTheme.textPrimary)
                .fixedSize()
            if let detail = status.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            if activeInlineTool != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activeInlineTool = nil
                    }
                } label: {
                    Text("完成")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    viewModel.isReplacingWorkspaceClip = false
                    viewModel.isShowingWorkspaceAddSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("素材")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func landscapeActionGrid(panelWidth: CGFloat) -> some View {
        let columnCount = panelWidth < 252 ? 3 : (panelWidth >= 380 ? 5 : 4)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: columnCount)
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: columns, spacing: 5) {
                if let textItem = viewModel.selectedWorkspaceTextItem {
                    landscapeGridButton(icon: "chevron.left", title: "返回", enabled: true) {
                        activeInlineTool = nil
                        viewModel.selectWorkspaceTextOverlay(nil)
                        if viewModel.selectedWorkspaceClipID == nil {
                            viewModel.selectWorkspaceClip(viewModel.workspaceTimeline.clips.first?.id)
                        }
                    }
                    landscapeGridButton(icon: "pencil", title: "编辑", enabled: true) {
                        viewModel.isShowingWorkspaceTextSheet = true
                    }
                    landscapeGridButton(icon: "plus.circle", title: "新增", enabled: true) {
                        viewModel.selectWorkspaceTextOverlay(nil)
                        viewModel.isShowingWorkspaceTextSheet = true
                    }
                    landscapeGridButton(icon: "trash", title: "删除", enabled: true, isDestructive: true) {
                        viewModel.deleteWorkspaceTextOverlay(id: textItem.id)
                    }
                } else if viewModel.selectedWorkspaceAudioClip != nil {
                    landscapeGridButton(icon: "chevron.left", title: "返回", enabled: true) {
                        activeInlineTool = nil
                        viewModel.selectWorkspaceAudioClip(nil)
                        if viewModel.selectedWorkspaceClipID == nil {
                            viewModel.selectWorkspaceClip(viewModel.workspaceTimeline.clips.first?.id)
                        }
                    }
                    landscapeGridButton(icon: "speaker.wave.2", title: "音量", enabled: true, isActive: activeInlineTool == .audioVolume) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            activeInlineTool = activeInlineTool == .audioVolume ? nil : .audioVolume
                        }
                    }
                    landscapeGridButton(icon: "chart.line.uptrend.xyaxis", title: "淡入出", enabled: true, isActive: activeInlineTool == .audioFade) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            activeInlineTool = activeInlineTool == .audioFade ? nil : .audioFade
                        }
                    }
                    landscapeGridButton(icon: "metronome", title: "卡点", enabled: true) {
                        activeInlineTool = nil
                        viewModel.openWorkspaceBeatSyncSheet()
                    }
                    landscapeGridButton(icon: "arrow.left.arrow.right", title: "替换", enabled: true) {
                        activeInlineTool = nil
                        viewModel.openWorkspaceMusicPicker(replacing: true)
                    }
                    landscapeGridButton(icon: "trash", title: "删除", enabled: true, isDestructive: true) {
                        activeInlineTool = nil
                        viewModel.deleteSelectedWorkspaceAudioClip()
                    }
                } else {
                    let hasSelection = viewModel.selectedWorkspaceClip != nil
                    let hasClips = !viewModel.workspaceTimeline.clips.isEmpty
                    let isPhotoSelected = viewModel.selectedWorkspaceClip.map { viewModel.isWorkspaceClipPhoto($0) } ?? false

                    landscapeGridButton(icon: "scissors", title: "分割", enabled: hasClips) {
                        viewModel.splitSelectedWorkspaceClipAtPlayhead()
                    }
                    landscapeGridButton(icon: "music.note", title: "音乐", enabled: true) {
                        activeInlineTool = nil
                        viewModel.openWorkspaceMusicPicker(replacing: false)
                    }
                    landscapeGridButton(icon: "metronome", title: "卡点", enabled: hasClips) {
                        activeInlineTool = nil
                        viewModel.openWorkspaceBeatSyncSheet()
                    }
                    landscapeGridButton(icon: "textformat", title: "文字", enabled: hasClips) {
                        activeInlineTool = nil
                        viewModel.selectWorkspaceTextOverlay(nil)
                        viewModel.isShowingWorkspaceTextSheet = true
                    }
                    landscapeGridButton(icon: "slider.horizontal.3", title: "去调色", enabled: hasClips) {
                        viewModel.openSelectedWorkspaceClipInDevelop()
                    }
                    if isPhotoSelected {
                        landscapeGridButton(icon: "clock", title: "时长", enabled: hasSelection, isActive: activeInlineTool == .duration) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .duration ? nil : .duration
                            }
                        }
                    } else {
                        landscapeGridButton(icon: "speedometer", title: "变速", enabled: hasSelection, isActive: activeInlineTool == .speed) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .speed ? nil : .speed
                            }
                        }
                        landscapeGridButton(icon: "speaker.wave.2", title: "音量", enabled: hasSelection, isActive: activeInlineTool == .volume) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .volume ? nil : .volume
                            }
                        }
                    }
                    landscapeGridButton(icon: "plus.square.on.square", title: "复制", enabled: hasSelection) {
                        viewModel.duplicateSelectedWorkspaceClip()
                    }
                    landscapeGridButton(icon: "arrow.left.to.line", title: "左移", enabled: hasSelection) {
                        viewModel.moveSelectedWorkspaceClip(offset: -1)
                    }
                    landscapeGridButton(icon: "arrow.right.to.line", title: "右移", enabled: hasSelection) {
                        viewModel.moveSelectedWorkspaceClip(offset: 1)
                    }
                    landscapeGridButton(icon: "arrow.left.arrow.right", title: "替换", enabled: hasSelection) {
                        viewModel.isReplacingWorkspaceClip = true
                        viewModel.isShowingWorkspaceAddSheet = true
                    }
                    landscapeGridButton(icon: "trash", title: "删除", enabled: hasSelection, isDestructive: true) {
                        activeInlineTool = nil
                        viewModel.deleteSelectedWorkspaceClip()
                    }
                }
            }
        }
    }

    private func landscapeGridButton(
        icon: String,
        title: String,
        enabled: Bool,
        isActive: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        !enabled ? VeyoTheme.textMuted :
                        isActive ? VeyoTheme.onAccent :
                        isDestructive ? VeyoTheme.destructive : VeyoTheme.textPrimary
                    )
                    .frame(height: 16)
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(
                        !enabled ? VeyoTheme.textMuted :
                        isActive ? VeyoTheme.onAccent : VeyoTheme.textSecondary
                    )
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.5)
            .background(
                isActive ? VeyoTheme.accent : VeyoTheme.controlSurface,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Middle Transport Bar

    private func transportBar(isLandscape: Bool) -> some View {
        let isEditingTransition = viewModel.activeTransitionEditClipID != nil
        return HStack(spacing: isLandscape ? 4 : 8) {
            HStack(spacing: isLandscape ? 6 : 14) {
                if !isEditingTransition {
                    Button {
                        viewModel.undoWorkspaceEdit()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: isLandscape ? 13 : 15, weight: .semibold))
                            .foregroundStyle(viewModel.canUndoWorkspace ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: isLandscape ? 24 : 32, height: isLandscape ? 24 : 32)
                    }
                    .disabled(!viewModel.canUndoWorkspace)

                    Button {
                        viewModel.redoWorkspaceEdit()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: isLandscape ? 13 : 15, weight: .semibold))
                            .foregroundStyle(viewModel.canRedoWorkspace ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: isLandscape ? 24 : 32, height: isLandscape ? 24 : 32)
                    }
                    .disabled(!viewModel.canRedoWorkspace)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                viewModel.toggleWorkspacePlayback()
            } label: {
                Image(systemName: viewModel.isWorkspacePlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: isLandscape ? 17 : 20, weight: .bold))
                    .foregroundStyle(viewModel.workspaceTimeline.clips.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                    .frame(width: isLandscape ? 30 : 44, height: isLandscape ? 28 : 36)
            }
            .disabled(viewModel.workspaceTimeline.clips.isEmpty)

            HStack(spacing: 6) {
                Text("\(formatMMSS(viewModel.workspacePlayheadSeconds)) / \(formatMMSS(viewModel.workspaceTotalDuration))")
                    .font(.system(size: isLandscape ? 10.5 : 13, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: true, vertical: false)

                if !isLandscape {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        OrientationManager.shared.toggleManualLandscape(currentlyLandscape: false)
                    } label: {
                        Image(systemName: "rectangle.landscape.rotate")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("横屏剪辑与预览")
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    // MARK: - Timeline Canvas (Fixed-Center Playhead + Adaptive Density Filmstrip Track)

    private struct TimelineTrackMetrics {
        let rulerHeight: CGFloat
        let textHeight: CGFloat
        let videoHeight: CGFloat
        let audioHeight: CGFloat
        let rowSpacing: CGFloat
        let isCompactRuler: Bool
        let isCompactMute: Bool
        let showsBottomTimecode: Bool
        let addButtonSize: CGFloat
        let videoTrackCenterY: CGFloat
        let playheadHeight: CGFloat
        let playheadCenterY: CGFloat
        let timecodeY: CGFloat

        init(availableHeight: CGFloat, hasTextOverlays: Bool) {
            let h = max(62, availableHeight)
            let isUltraCompact = h < 92
            let isCompact = h < 126

            // Hide redundant bottom timecode badge when compressed (top transport bar already shows it)
            let showsTC = h >= 134
            self.showsBottomTimecode = showsTC
            let timecodeReserve: CGFloat = showsTC ? 22 : 2
            let usableH = max(58, h - timecodeReserve)

            let rowCount: CGFloat = hasTextOverlays ? 4 : 3
            let spacing: CGFloat = isUltraCompact ? 3 : (isCompact ? 4 : 7)
            let rulerH: CGFloat = isUltraCompact ? 12 : (isCompact ? 15 : 22)
            let textH: CGFloat = hasTextOverlays ? (isUltraCompact ? 16 : (isCompact ? 20 : 26)) : 0

            let remainingForVideoAudio = max(44, usableH - rulerH - textH - spacing * (rowCount - 1))
            let rawAudioH = min(38, max(16, floor(remainingForVideoAudio * 0.36)))
            let rawVideoH = min(56, max(28, remainingForVideoAudio - rawAudioH))

            self.rulerHeight = rulerH
            self.textHeight = textH
            self.videoHeight = rawVideoH
            self.audioHeight = rawAudioH
            self.rowSpacing = spacing
            self.isCompactRuler = rulerH < 18
            self.isCompactMute = rawVideoH < 42
            self.addButtonSize = rawVideoH < 42 ? 28 : 34

            let totalTracksH = rulerH + textH + rawVideoH + rawAudioH + spacing * (rowCount - 1)
            let videoTopY = rulerH + spacing + (hasTextOverlays ? (textH + spacing) : 0)
            self.videoTrackCenterY = videoTopY + rawVideoH * 0.5
            self.playheadHeight = min(usableH - 2, totalTracksH)
            self.playheadCenterY = max(playheadHeight * 0.5 + 1, totalTracksH * 0.5)
            self.timecodeY = min(h - 10, totalTracksH + 11)
        }
    }

    private var timelineCanvas: some View {
        GeometryReader { geo in
            let viewportWidth = max(1, geo.size.width)
            let halfWidth = viewportWidth / 2
            let hasText = !viewModel.workspaceTimeline.textOverlays.isEmpty
            let metrics = TimelineTrackMetrics(availableHeight: geo.size.height, hasTextOverlays: hasText)

            ZStack(alignment: .topLeading) {
                // Native Apple 120Hz inertial ScrollView with leading/trailing halfWidth padding
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                        timeRulerView(compact: metrics.isCompactRuler)
                            .frame(height: metrics.rulerHeight)

                        if hasText {
                            textTrackRow(height: metrics.textHeight)
                                .frame(height: metrics.textHeight)
                        }

                        clipTrackRow(height: metrics.videoHeight)
                            .frame(height: metrics.videoHeight)
                            .overlay(alignment: .leading) {
                                originalAudioMuteButton(height: metrics.videoHeight, compact: metrics.isCompactMute)
                                    .offset(x: metrics.isCompactMute ? -38 : -58)
                            }

                        musicTrackRow(height: metrics.audioHeight)
                            .frame(height: metrics.audioHeight)
                    }
                    .padding(.horizontal, halfWidth)
                }
                .scrollPosition($scrollPosition)
                .onScrollPhaseChange { _, newPhase in
                    switch newPhase {
                    case .interacting, .decelerating:
                        isUserScrollingTimeline = true
                        if viewModel.isWorkspacePlaying {
                            viewModel.pauseWorkspacePlayback()
                        }
                    case .idle:
                        if isUserScrollingTimeline {
                            isUserScrollingTimeline = false
                            viewModel.seekWorkspace(to: viewModel.workspacePlayheadSeconds, accurate: true)
                        }
                    default:
                        break
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.x + geometry.contentInsets.leading
                } action: { _, newOffsetX in
                    guard !isProgrammaticScroll else { return }
                    guard isUserScrollingTimeline else { return }
                    let targetSeconds = max(0, min(viewModel.workspaceTotalDuration, Double(newOffsetX / pixelsPerSecond)))
                    if let hit = viewModel.workspaceTimeline.hitTest(timelineSeconds: targetSeconds),
                       hit.clip.id != lastCrossedClipID {
                        if lastCrossedClipID != nil {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        lastCrossedClipID = hit.clip.id
                    }
                    viewModel.seekWorkspace(to: targetSeconds, accurate: false)
                }
                .onChange(of: viewModel.workspacePlayheadSeconds) { _, newSec in
                    guard !isUserScrollingTimeline else { return }
                    let targetX = max(0, CGFloat(newSec) * pixelsPerSecond)
                    isProgrammaticScroll = true
                    scrollPosition.scrollTo(x: targetX)
                    DispatchQueue.main.async {
                        isProgrammaticScroll = false
                    }
                }
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            pixelsPerSecond = min(max(basePixelsPerSecond * scale, 28), 140)
                            let targetX = max(0, CGFloat(viewModel.workspacePlayheadSeconds) * pixelsPerSecond)
                            isProgrammaticScroll = true
                            scrollPosition.scrollTo(x: targetX)
                        }
                        .onEnded { _ in
                            basePixelsPerSecond = pixelsPerSecond
                            isProgrammaticScroll = false
                        }
                )

                // Fixed-center white vertical playhead line spanning active tracks
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: metrics.playheadHeight)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                }
                .position(x: halfWidth, y: metrics.playheadCenterY)
                .allowsHitTesting(false)

                if metrics.showsBottomTimecode {
                    Text(formatMMSS(viewModel.workspacePlayheadSeconds))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .position(x: halfWidth, y: metrics.timecodeY)
                        .allowsHitTesting(false)
                }

                // Floating right '+' button aligned dynamically with the video clip track center
                Button {
                    viewModel.isReplacingWorkspaceClip = false
                    viewModel.isShowingWorkspaceAddSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: metrics.isCompactMute ? 15 : 18, weight: .bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(width: metrics.addButtonSize, height: metrics.addButtonSize)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                }
                .position(x: viewportWidth - 14 - metrics.addButtonSize * 0.5, y: metrics.videoTrackCenterY)
            }
            .frame(width: viewportWidth, height: geo.size.height)
            .clipped()
        }
    }

    private func timeRulerView(compact: Bool) -> some View {
        let totalSec = max(4, Int(ceil(viewModel.workspaceTotalDuration)) + 2)
        let stepSec = pixelsPerSecond < 42 ? 2 : 1
        return ZStack(alignment: .leading) {
            ForEach(Array(stride(from: 0, through: totalSec, by: stepSec)), id: \.self) { sec in
                if compact {
                    Text(formatMMSS(Double(sec)))
                        .font(.system(size: 8.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textSecondary.opacity(0.75))
                        .offset(x: CGFloat(sec) * pixelsPerSecond - 12)
                } else {
                    VStack(spacing: 2) {
                        Text(formatMMSS(Double(sec)))
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.textSecondary.opacity(0.75))
                        Circle()
                            .fill(VeyoTheme.textSecondary.opacity(0.5))
                            .frame(width: 3, height: 3)
                    }
                    .offset(x: CGFloat(sec) * pixelsPerSecond - 14)
                }
            }
        }
        .frame(width: max(120, CGFloat(totalSec) * pixelsPerSecond), alignment: .leading)
    }

    private func clipTrackRow(height: CGFloat) -> some View {
        let clips = viewModel.workspaceTimeline.clips
        let compactBadge = height < 40
        return HStack(spacing: 0) {
            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                let clipWidth = max(36, CGFloat(clip.timelineDurationSeconds) * pixelsPerSecond)
                let isSelected = viewModel.selectedWorkspaceClipID == clip.id

                ZStack(alignment: .trailing) {
                    clipBlockView(clip: clip, width: clipWidth, height: height, isSelected: isSelected)

                    if index < clips.count - 1 {
                        transitionBadge(for: clip, compact: compactBadge)
                            .offset(x: compactBadge ? 9 : 11)
                            .zIndex(5)
                    }
                }
                .zIndex(isSelected ? 4 : 1)
            }
        }
    }

    private func clipBlockView(clip: WorkspaceTimelineClip, width: CGFloat, height: CGFloat, isSelected: Bool) -> some View {
        let frames = viewModel.workspaceFilmstrips[clip.mediaItemID] ?? []
        let thumb = viewModel.thumbnails[clip.mediaItemID]
        let tileCount = max(1, Int(ceil(width / max(28, height * 0.85))))
        let isCompact = height < 40

        return ZStack {
            // Filmstrip tiles
            HStack(spacing: 0) {
                ForEach(0..<tileCount, id: \.self) { idx in
                    let img: UIImage? = {
                        if !frames.isEmpty {
                            let mapped = min(frames.count - 1, (idx * frames.count) / tileCount)
                            return frames[mapped]
                        }
                        return thumb
                    }()
                    if let img {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: width / CGFloat(tileCount), height: height)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(VeyoTheme.controlSurface)
                            .frame(width: width / CGFloat(tileCount), height: height)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            // Duration / photo pill inside clip (offset past trim handle when selected)
            VStack {
                HStack(spacing: 2.5) {
                    if viewModel.isWorkspaceClipPhoto(clip) {
                        Image(systemName: "photo")
                            .font(.system(size: isCompact ? 7 : 8, weight: .bold))
                            .foregroundStyle(VeyoTheme.accent)
                    }
                    Text(String(format: "%.1fs", clip.timelineDurationSeconds))
                        .font(.system(size: isCompact ? 8 : 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, isCompact ? 3 : 4)
                .padding(.vertical, isCompact ? 1 : 1.5)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, isCompact ? 2 : 4)
            .padding(.leading, isSelected ? 14 : 4)
            .allowsHitTesting(false)

            // Selected border + draggable trim handles
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(VeyoTheme.accent, lineWidth: isCompact ? 2 : 2.5)

                HStack {
                    trimHandleView(isLeading: true, clip: clip, height: height)
                    Spacer()
                    trimHandleView(isLeading: false, clip: clip, height: height)
                }
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.black.opacity(0.55), lineWidth: 1)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectWorkspaceClip(clip.id)
        }
    }

    private func trimHandleView(isLeading: Bool, clip: WorkspaceTimelineClip, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(VeyoTheme.accent)
            .frame(width: 11, height: height)
            .overlay(
                Capsule()
                    .fill(VeyoTheme.onAccent)
                    .frame(width: 2.5, height: max(10, min(18, height * 0.36)))
            )
            .contentShape(Rectangle().inset(by: -6))
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if viewModel.isWorkspacePlaying {
                            viewModel.pauseWorkspacePlayback()
                        }
                        if trimAnchorStart == nil {
                            trimAnchorStart = clip.sourceStartSeconds
                            trimAnchorEnd = clip.sourceEndSeconds
                            hasCommittedTrimUndo = false
                        }
                        let deltaTimeline = Double(value.translation.width / pixelsPerSecond)
                        let deltaSource = deltaTimeline * clip.speed
                        let shouldCommitUndo = !hasCommittedTrimUndo
                        hasCommittedTrimUndo = true
                        if isLeading {
                            let newStart = (trimAnchorStart ?? clip.sourceStartSeconds) + deltaSource
                            viewModel.trimWorkspaceClip(id: clip.id, sourceStart: newStart, sourceEnd: nil, commitUndo: shouldCommitUndo)
                        } else {
                            let rawNewEnd = (trimAnchorEnd ?? clip.sourceEndSeconds) + deltaSource
                            let safeSpeed = max(0.25, clip.speed)
                            let clipStartTimeline = viewModel.workspaceClipTimelineStartSeconds(id: clip.id)
                            let rawTimelineDur = max(0.2, (rawNewEnd - clip.sourceStartSeconds) / safeSpeed)
                            let rawTimelineEnd = clipStartTimeline + rawTimelineDur
                            var finalSourceEnd = rawNewEnd
                            if let snappedTimelineEnd = viewModel.snapTimelineSecondsToBeatIfEnabled(rawTimelineEnd, tolerance: 0.10) {
                                let snappedDur = max(0.25, snappedTimelineEnd - clipStartTimeline)
                                finalSourceEnd = clip.sourceStartSeconds + snappedDur * safeSpeed
                                if lastBeatSnapTimelineTime == nil || abs((lastBeatSnapTimelineTime ?? -1) - snappedTimelineEnd) > 0.02 {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    lastBeatSnapTimelineTime = snappedTimelineEnd
                                }
                            } else {
                                lastBeatSnapTimelineTime = nil
                            }
                            viewModel.trimWorkspaceClip(id: clip.id, sourceStart: nil, sourceEnd: finalSourceEnd, commitUndo: shouldCommitUndo)
                        }
                    }
                    .onEnded { _ in
                        trimAnchorStart = nil
                        trimAnchorEnd = nil
                        hasCommittedTrimUndo = false
                        lastBeatSnapTimelineTime = nil
                        viewModel.seekWorkspace(to: viewModel.workspacePlayheadSeconds, accurate: true)
                    }
            )
    }

    private func transitionBadge(for clip: WorkspaceTimelineClip, compact: Bool) -> some View {
        let activeConfig = clip.resolvedTransition
        let hasTransition = activeConfig != nil
        let badgeSize: CGFloat = compact ? 18 : 22
        return Button {
            activeInlineTool = nil
            withAnimation(.developPanelSpring) {
                viewModel.openWorkspaceTransitionEditor(for: clip.id)
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous)
                    .fill(hasTransition ? VeyoTheme.accent : Color.white)
                    .frame(width: badgeSize, height: badgeSize)
                    .shadow(color: .black.opacity(0.45), radius: 2)
                Image(systemName: hasTransition ? WorkspaceTransitionCatalog.symbolName(for: activeConfig?.effectID ?? "") : "plus")
                    .font(.system(size: compact ? 9.5 : (hasTransition ? 11 : 12), weight: .bold))
                    .foregroundStyle(hasTransition ? VeyoTheme.onAccent : Color.black)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasTransition ? "编辑转场：\(activeConfig?.name ?? "")" : "添加转场")
    }

    // MARK: - Inline Speed / Volume Control

    private func inlineToolBar(tool: WorkspaceInlineTool, clip: WorkspaceTimelineClip) -> some View {
        HStack(spacing: 10) {
            switch tool {
            case .speed:
                Text("变速")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach([0.25, 0.5, 1.0, 1.5, 2.0, 4.0], id: \.self) { rate in
                            let active = abs(clip.speed - rate) < 0.01
                            Button {
                                viewModel.updateSelectedWorkspaceClipSpeed(rate)
                            } label: {
                                Text(String(format: "%.2gx", rate))
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(active ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                            }
                        }
                    }
                }
            case .volume:
                Button {
                    viewModel.updateSelectedWorkspaceClipVolume(clip.volume > 0.01 ? 0.0 : 1.0)
                } label: {
                    Image(systemName: clip.volume > 0.01 ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(VeyoTheme.accent)
                }
                Slider(
                    value: Binding(
                        get: { clip.volume },
                        set: { viewModel.updateSelectedWorkspaceClipVolume($0) }
                    ),
                    in: 0...1
                )
                .tint(VeyoTheme.accent)
                Text("\(Int(round(clip.volume * 100)))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(width: 40, alignment: .trailing)
            case .duration:
                Text("时长")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach([1.0, 2.0, 3.0, 5.0, 8.0, 10.0], id: \.self) { sec in
                            let active = abs(clip.timelineDurationSeconds - sec) < 0.05
                            Button {
                                viewModel.updateSelectedWorkspaceClipDuration(sec, commitUndo: true)
                            } label: {
                                Text("\(Int(sec))s")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(active ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                            }
                        }
                    }
                }
                Slider(
                    value: Binding(
                        get: { clip.timelineDurationSeconds },
                        set: { viewModel.updateSelectedWorkspaceClipDuration($0, commitUndo: false) }
                    ),
                    in: 0.5...15.0,
                    step: 0.5
                )
                .tint(VeyoTheme.accent)
                .frame(width: 82)
                Text(String(format: "%.1fs", clip.timelineDurationSeconds))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(width: 34, alignment: .trailing)
            default:
                EmptyView()
            }

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    activeInlineTool = nil
                }
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(VeyoTheme.accent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(VeyoTheme.surface)
    }

    // MARK: - Original Audio Mute Toggle & Music Track Row

    private func originalAudioMuteButton(height: CGFloat, compact: Bool) -> some View {
        let isMuted = viewModel.workspaceTimeline.isOriginalAudioMuted
        return Button {
            viewModel.toggleWorkspaceOriginalAudioMuted()
        } label: {
            if compact {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isMuted ? Color.red.opacity(0.9) : VeyoTheme.textPrimary.opacity(0.85))
                    .frame(width: 30, height: height)
                    .background(VeyoTheme.controlSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            } else {
                VStack(spacing: 4) {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isMuted ? Color.red.opacity(0.9) : VeyoTheme.textPrimary.opacity(0.85))
                    Text(isMuted ? "原声关" : "原声开")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isMuted ? Color.red.opacity(0.85) : VeyoTheme.textSecondary)
                }
                .frame(width: 48, height: height)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isMuted ? "原声关" : "原声开")
    }

    private func musicTrackRow(height: CGFloat) -> some View {
        let audioClips = viewModel.workspaceTimeline.audioClips
        let placeholderWidth = max(200, CGFloat(max(viewModel.workspaceTotalDuration, 4.0)) * pixelsPerSecond)
        let isSlim = height < 24

        return ZStack(alignment: .leading) {
            if audioClips.isEmpty {
                Button {
                    viewModel.openWorkspaceMusicPicker(replacing: false)
                } label: {
                    HStack(spacing: isSlim ? 4 : 6) {
                        Image(systemName: "music.note")
                            .font(.system(size: isSlim ? 9.5 : 12, weight: .semibold))
                        Text("添加音乐")
                            .font(.system(size: isSlim ? 9.5 : 12, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, isSlim ? 8 : 12)
                    .frame(width: placeholderWidth, height: height)
                    .background(
                        RoundedRectangle(cornerRadius: isSlim ? 5 : 7, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: isSlim ? 5 : 7, style: .continuous)
                            .stroke(Color.white.opacity(0.06), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            } else {
                ForEach(audioClips) { audioClip in
                    let clipWidth = max(54, CGFloat(audioClip.timelineDurationSeconds) * pixelsPerSecond)
                    let isSelected = viewModel.selectedWorkspaceAudioClipID == audioClip.id
                    audioClipBlockView(clip: audioClip, width: clipWidth, height: height, isSelected: isSelected)
                        .offset(x: CGFloat(audioClip.timelineStartSeconds) * pixelsPerSecond)
                }
            }
        }
        .frame(height: height, alignment: .leading)
    }

    private func audioClipBlockView(clip: WorkspaceAudioClip, width: CGFloat, height: CGFloat, isSelected: Bool) -> some View {
        let isSlim = height < 24
        let cornerRadius: CGFloat = isSlim ? 5 : 7
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.teal.opacity(isSelected ? 0.34 : 0.22))

            // Lightweight waveform bars
            audioWaveformBars(peaks: clip.waveformPeaks, width: max(12, width - 8), height: height)
                .padding(.horizontal, 4)
                .allowsHitTesting(false)

            // Beat / downbeat / climax markers overlay on the audio waveform
            if let analysis = clip.beatAnalysis {
                audioBeatMarkersOverlay(clip: clip, analysis: analysis, width: width, height: height)
                    .allowsHitTesting(false)
            }

            // Title & quick metadata pill
            HStack(spacing: isSlim ? 3 : 5) {
                Image(systemName: "music.note")
                    .font(.system(size: isSlim ? 8.5 : 10, weight: .bold))
                Text(clip.title)
                    .font(.system(size: isSlim ? 9.5 : 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !isSlim, let bpm = clip.beatAnalysis?.bpm {
                    Text("\(Int(bpm.rounded())) BPM")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(.black.opacity(0.42), in: Capsule())
                }
                if !isSlim && (clip.fadeInSeconds > 0.05 || clip.fadeOutSeconds > 0.05) {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                Text("\(Int(round(clip.volume * 100)))%")
                    .font(.system(size: isSlim ? 8 : 9, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, isSelected ? 15 : 8)
            .allowsHitTesting(false)

            if isSelected {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.teal, lineWidth: isSlim ? 1.5 : 2)

                HStack {
                    audioTrimHandleView(isLeading: true, clip: clip, height: height)
                    Spacer()
                    audioTrimHandleView(isLeading: false, clip: clip, height: height)
                }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.teal.opacity(0.45), lineWidth: 1)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture {
            activeInlineTool = nil
            viewModel.selectWorkspaceAudioClip(clip.id)
        }
    }

    private func audioBeatMarkersOverlay(
        clip: WorkspaceAudioClip,
        analysis: WorkspaceAudioBeatAnalysis,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let dur = max(0.2, clip.timelineDurationSeconds)
        let startSec = clip.sourceStartSeconds
        let endSec = clip.sourceEndSeconds
        let markers = analysis.markers
        let isSlim = height < 24

        return Canvas { context, size in
            for marker in markers {
                guard marker.isEnabled, marker.timeSeconds >= startSec, marker.timeSeconds <= endSec else { continue }
                let fraction = (marker.timeSeconds - startSec) / dur
                let x = CGFloat(fraction) * size.width
                switch marker.kind {
                case .peak:
                    let barRect = CGRect(x: x - 0.75, y: 4, width: 1.5, height: max(4, size.height - 8))
                    context.fill(Path(barRect), with: .color(VeyoTheme.warningAmber.opacity(0.85)))
                    let r: CGFloat = isSlim ? 2.2 : 3.2
                    var diamond = Path()
                    diamond.move(to: CGPoint(x: x, y: 2))
                    diamond.addLine(to: CGPoint(x: x + r, y: 2 + r))
                    diamond.addLine(to: CGPoint(x: x, y: 2 + r * 2))
                    diamond.addLine(to: CGPoint(x: x - r, y: 2 + r))
                    diamond.closeSubpath()
                    context.fill(diamond, with: .color(VeyoTheme.warningAmber))
                case .downbeat:
                    let tickH: CGFloat = isSlim ? 5 : 7
                    let tickRect = CGRect(x: x - 1, y: size.height - tickH - 2, width: 2, height: tickH)
                    context.fill(Path(roundedRect: tickRect, cornerRadius: 1), with: .color(VeyoTheme.accent))
                case .beat:
                    let dotRect = CGRect(x: x - 1.5, y: size.height - 5.5, width: 3, height: 3)
                    context.fill(Path(ellipseIn: dotRect), with: .color(Color.white.opacity(0.55)))
                }
            }
        }
        .frame(width: width, height: height)
    }

    private func audioWaveformBars(peaks: [Float], width: CGFloat, height: CGFloat) -> some View {
        let barCount = max(8, min(96, Int(width / 4.5)))
        let sourcePeaks = peaks.isEmpty ? [Float](repeating: 0.4, count: barCount) : peaks
        return Canvas { context, size in
            let maxBarH = max(6, size.height - 8)
            let stepX = size.width / CGFloat(max(1, barCount))
            let barW: CGFloat = min(2.0, max(1.0, stepX - 1.5))
            let color = Color.teal.opacity(0.55)
            for idx in 0..<barCount {
                let mappedIdx = min(sourcePeaks.count - 1, (idx * sourcePeaks.count) / barCount)
                let level = CGFloat(max(0.15, min(1.0, sourcePeaks[mappedIdx])))
                let h = max(3, level * maxBarH)
                let x = CGFloat(idx) * stepX + (stepX - barW) * 0.5
                let y = (size.height - h) * 0.5
                let rect = CGRect(x: x, y: y, width: barW, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: barW * 0.5), with: .color(color))
            }
        }
        .frame(width: width, height: height)
    }

    private func audioTrimHandleView(isLeading: Bool, clip: WorkspaceAudioClip, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color.teal)
            .frame(width: 11, height: height)
            .overlay(
                Capsule()
                    .fill(Color.black.opacity(0.85))
                    .frame(width: 2, height: max(8, min(14, height * 0.42)))
            )
            .contentShape(Rectangle().inset(by: -6))
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if viewModel.isWorkspacePlaying {
                            viewModel.pauseWorkspacePlayback()
                        }
                        if audioTrimAnchorStart == nil {
                            audioTrimAnchorStart = clip.sourceStartSeconds
                            audioTrimAnchorEnd = clip.sourceEndSeconds
                            audioTrimAnchorTimelineStart = clip.timelineStartSeconds
                            hasCommittedTrimUndo = false
                        }
                        let deltaSec = Double(value.translation.width / pixelsPerSecond)
                        let shouldCommitUndo = !hasCommittedTrimUndo
                        hasCommittedTrimUndo = true
                        if isLeading {
                            let baseStart = audioTrimAnchorStart ?? clip.sourceStartSeconds
                            let baseEnd = audioTrimAnchorEnd ?? clip.sourceEndSeconds
                            let baseTimeline = audioTrimAnchorTimelineStart ?? clip.timelineStartSeconds
                            let newStart = min(max(0, baseStart + deltaSec), max(0, baseEnd - 0.3))
                            let appliedDelta = newStart - baseStart
                            viewModel.trimWorkspaceAudioClip(
                                id: clip.id,
                                newSourceStart: newStart,
                                newSourceEnd: baseEnd,
                                newTimelineStart: max(0, baseTimeline + appliedDelta),
                                commitUndo: shouldCommitUndo
                            )
                        } else {
                            let baseStart = audioTrimAnchorStart ?? clip.sourceStartSeconds
                            let baseEnd = audioTrimAnchorEnd ?? clip.sourceEndSeconds
                            let newEnd = min(max(baseStart + 0.3, baseEnd + deltaSec), clip.sourceTotalDurationSeconds)
                            viewModel.trimWorkspaceAudioClip(
                                id: clip.id,
                                newSourceStart: baseStart,
                                newSourceEnd: newEnd,
                                newTimelineStart: nil,
                                commitUndo: shouldCommitUndo
                            )
                        }
                    }
                    .onEnded { _ in
                        audioTrimAnchorStart = nil
                        audioTrimAnchorEnd = nil
                        audioTrimAnchorTimelineStart = nil
                        hasCommittedTrimUndo = false
                    }
            )
    }

    private func audioInlineToolBar(tool: WorkspaceInlineTool, clip: WorkspaceAudioClip) -> some View {
        HStack(spacing: 10) {
            switch tool {
            case .audioVolume:
                Button {
                    viewModel.setSelectedWorkspaceAudioVolume(clip.volume > 0.01 ? 0.0 : 0.85, commitUndo: true)
                } label: {
                    Image(systemName: clip.volume > 0.01 ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.teal)
                }
                Slider(
                    value: Binding(
                        get: { clip.volume },
                        set: { viewModel.setSelectedWorkspaceAudioVolume($0, commitUndo: false) }
                    ),
                    in: 0...1
                )
                .tint(.teal)
                Text("\(Int(round(clip.volume * 100)))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(width: 40, alignment: .trailing)
            case .audioFade:
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Text("淡入")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 28, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { clip.fadeInSeconds },
                                set: { viewModel.setSelectedWorkspaceAudioFade(fadeIn: $0, fadeOut: clip.fadeOutSeconds) }
                            ),
                            in: 0...5.0,
                            step: 0.1
                        )
                        .tint(.teal)
                        Text(String(format: "%.1fs", clip.fadeInSeconds))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        Text("淡出")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 28, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { clip.fadeOutSeconds },
                                set: { viewModel.setSelectedWorkspaceAudioFade(fadeIn: clip.fadeInSeconds, fadeOut: $0) }
                            ),
                            in: 0...5.0,
                            step: 0.1
                        )
                        .tint(.teal)
                        Text(String(format: "%.1fs", clip.fadeOutSeconds))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            default:
                EmptyView()
            }

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    activeInlineTool = nil
                }
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.teal)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(VeyoTheme.surface)
    }

    // MARK: - Bottom Contextual Action Toolbar

    private func textTrackRow(height: CGFloat) -> some View {
        let totalWidth = max(120, CGFloat(max(viewModel.workspaceTotalDuration, 1.0)) * pixelsPerSecond)
        let isSlim = height < 22
        return ZStack(alignment: .leading) {
            Color.clear.frame(width: totalWidth, height: height)
            ForEach(viewModel.workspaceTimeline.textOverlays) { item in
                let isSelected = viewModel.selectedWorkspaceTextID == item.id
                let x = CGFloat(item.startSeconds) * pixelsPerSecond
                let w = max(44, CGFloat(item.durationSeconds) * pixelsPerSecond)
                HStack(spacing: isSlim ? 3 : 4) {
                    Image(systemName: "textformat")
                        .font(.system(size: isSlim ? 8 : 9, weight: .bold))
                    Text(item.text)
                        .font(.system(size: isSlim ? 9 : 10, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, isSlim ? 5 : 7)
                .frame(width: w, height: max(14, height - 2), alignment: .leading)
                .background(
                    (isSelected ? Color.purple : Color.purple.opacity(0.68)),
                    in: RoundedRectangle(cornerRadius: isSlim ? 4 : 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: isSlim ? 4 : 6, style: .continuous)
                        .stroke(isSelected ? Color.white : Color.purple.opacity(0.4), lineWidth: isSelected ? 1.5 : 0.8)
                )
                .offset(x: x)
                .onTapGesture {
                    viewModel.selectWorkspaceTextOverlay(item.id)
                }
                .onLongPressGesture(minimumDuration: 0.35) {
                    viewModel.selectWorkspaceTextOverlay(item.id)
                    viewModel.isShowingWorkspaceTextSheet = true
                }
            }
        }
        .frame(width: totalWidth, height: height, alignment: .leading)
    }

    private func workspaceHexColor(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0xFFFFFF
        if cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&rgb) {
            return Color(
                red: Double((rgb >> 16) & 0xFF) / 255.0,
                green: Double((rgb >> 8) & 0xFF) / 255.0,
                blue: Double(rgb & 0xFF) / 255.0
            )
        }
        return .white
    }

    private var bottomActionToolbar: some View {
        if let textItem = viewModel.selectedWorkspaceTextItem {
            return AnyView(
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 24) {
                        workspaceToolButton(icon: "chevron.left", title: "返回", enabled: true) {
                            activeInlineTool = nil
                            viewModel.selectWorkspaceTextOverlay(nil)
                            if viewModel.selectedWorkspaceClipID == nil {
                                viewModel.selectWorkspaceClip(viewModel.workspaceTimeline.clips.first?.id)
                            }
                        }
                        workspaceToolButton(icon: "pencil", title: "编辑文字", enabled: true) {
                            viewModel.isShowingWorkspaceTextSheet = true
                        }
                        workspaceToolButton(icon: "plus.circle", title: "新增字幕", enabled: true) {
                            viewModel.selectWorkspaceTextOverlay(nil)
                            viewModel.isShowingWorkspaceTextSheet = true
                        }
                        workspaceToolButton(icon: "trash", title: "删除", enabled: true, isDestructive: true) {
                            viewModel.deleteWorkspaceTextOverlay(id: textItem.id)
                        }
                    }
                    .padding(.horizontal, 18)
                }
            )
        }

        if viewModel.selectedWorkspaceAudioClip != nil {
            return AnyView(
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 24) {
                        workspaceToolButton(icon: "chevron.left", title: "返回", enabled: true) {
                            activeInlineTool = nil
                            viewModel.selectWorkspaceAudioClip(nil)
                            if viewModel.selectedWorkspaceClipID == nil {
                                viewModel.selectWorkspaceClip(viewModel.workspaceTimeline.clips.first?.id)
                            }
                        }
                        workspaceToolButton(
                            icon: "speaker.wave.2",
                            title: "音量",
                            enabled: true,
                            isActive: activeInlineTool == .audioVolume
                        ) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .audioVolume ? nil : .audioVolume
                            }
                        }
                        workspaceToolButton(
                            icon: "chart.line.uptrend.xyaxis",
                            title: "淡入淡出",
                            enabled: true,
                            isActive: activeInlineTool == .audioFade
                        ) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .audioFade ? nil : .audioFade
                            }
                        }
                        workspaceToolButton(icon: "metronome", title: "卡点", enabled: true) {
                            activeInlineTool = nil
                            viewModel.openWorkspaceBeatSyncSheet()
                        }
                        workspaceToolButton(icon: "arrow.left.arrow.right", title: "替换", enabled: true) {
                            activeInlineTool = nil
                            viewModel.openWorkspaceMusicPicker(replacing: true)
                        }
                        workspaceToolButton(icon: "trash", title: "删除", enabled: true, isDestructive: true) {
                            activeInlineTool = nil
                            viewModel.deleteSelectedWorkspaceAudioClip()
                        }
                    }
                    .padding(.horizontal, 18)
                }
            )
        }

        let hasSelection = viewModel.selectedWorkspaceClip != nil
        let hasClips = !viewModel.workspaceTimeline.clips.isEmpty
        let isPhotoSelected = viewModel.selectedWorkspaceClip.map { viewModel.isWorkspaceClipPhoto($0) } ?? false

        return AnyView(
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    workspaceToolButton(icon: "scissors", title: "分割", enabled: hasClips) {
                        viewModel.splitSelectedWorkspaceClipAtPlayhead()
                    }
                    workspaceToolButton(icon: "music.note", title: "音乐", enabled: true) {
                        activeInlineTool = nil
                        viewModel.openWorkspaceMusicPicker(replacing: false)
                    }
                    workspaceToolButton(icon: "metronome", title: "卡点", enabled: hasClips) {
                        activeInlineTool = nil
                        viewModel.openWorkspaceBeatSyncSheet()
                    }
                    workspaceToolButton(icon: "textformat", title: "文字", enabled: hasClips) {
                        activeInlineTool = nil
                        viewModel.selectWorkspaceTextOverlay(nil)
                        viewModel.isShowingWorkspaceTextSheet = true
                    }
                    workspaceToolButton(icon: "plus.square.on.square", title: "复制", enabled: hasSelection) {
                        viewModel.duplicateSelectedWorkspaceClip()
                    }
                    workspaceToolButton(icon: "trash", title: "删除", enabled: hasSelection, isDestructive: true) {
                        activeInlineTool = nil
                        viewModel.deleteSelectedWorkspaceClip()
                    }
                    if isPhotoSelected {
                        workspaceToolButton(icon: "clock", title: "时长", enabled: hasSelection, isActive: activeInlineTool == .duration) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .duration ? nil : .duration
                            }
                        }
                    } else {
                        workspaceToolButton(icon: "speedometer", title: "变速", enabled: hasSelection, isActive: activeInlineTool == .speed) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .speed ? nil : .speed
                            }
                        }
                        workspaceToolButton(icon: "speaker.wave.2", title: "音量", enabled: hasSelection, isActive: activeInlineTool == .volume) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                activeInlineTool = activeInlineTool == .volume ? nil : .volume
                            }
                        }
                    }
                    workspaceToolButton(icon: "slider.horizontal.3", title: "去调色", enabled: hasClips) {
                        viewModel.openSelectedWorkspaceClipInDevelop()
                    }
                    workspaceToolButton(icon: "arrow.left.to.line", title: "左移", enabled: hasSelection) {
                        viewModel.moveSelectedWorkspaceClip(offset: -1)
                    }
                    workspaceToolButton(icon: "arrow.right.to.line", title: "右移", enabled: hasSelection) {
                        viewModel.moveSelectedWorkspaceClip(offset: 1)
                    }
                    workspaceToolButton(icon: "arrow.left.arrow.right", title: "替换", enabled: hasSelection) {
                        viewModel.isReplacingWorkspaceClip = true
                        viewModel.isShowingWorkspaceAddSheet = true
                    }
                }
                .padding(.horizontal, 18)
            }
        )
    }

    private func workspaceToolButton(
        icon: String,
        title: String,
        enabled: Bool,
        isActive: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(
                        !enabled ? VeyoTheme.textMuted :
                        isActive ? VeyoTheme.accent :
                        isDestructive ? VeyoTheme.destructive : VeyoTheme.textPrimary
                    )
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(
                        !enabled ? VeyoTheme.textMuted :
                        isActive ? VeyoTheme.accent : VeyoTheme.textSecondary
                    )
            }
            .frame(minWidth: 38)
        }
        .disabled(!enabled)
    }

    private func formatMMSS(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let m = clamped / 60
        let s = clamped % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Dedicated Inline Transition Picker Dock (CapCut-Style + Cloud-Extensible Scaffold)

private struct WorkspaceTransitionDockView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var selectedCategory: WorkspaceTransitionCategory = .basic

    private var activeTransition: WorkspaceTransitionConfig? {
        viewModel.activeTransitionEditClip?.resolvedTransition
    }

    private var currentCategoryEntries: [WorkspaceTransitionCatalogEntry] {
        WorkspaceTransitionCatalog.entries(in: selectedCategory, cloudEntries: viewModel.cloudTransitionEntries)
    }

    var body: some View {
        VStack(spacing: 12) {
            // Optional Duration Slider Row (shown smoothly when a transition is active)
            if let transition = activeTransition {
                HStack(spacing: 10) {
                    Text("转场时长")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(VeyoTheme.textSecondary)

                    Slider(
                        value: Binding(
                            get: { transition.durationSeconds },
                            set: { viewModel.updateActiveWorkspaceTransitionDuration($0) }
                        ),
                        in: WorkspaceTransitionConfig.minDurationSeconds...WorkspaceTransitionConfig.maxDurationSeconds,
                        step: 0.05
                    )
                    .tint(VeyoTheme.accent)

                    Text(String(format: "%.1fs", transition.durationSeconds))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }

            // Category Tab Bar: [⊘ Clear] | 基础转场 | 运镜转场 | 遮罩转场 | 特效转场 | 云端
            HStack(spacing: 14) {
                Button {
                    viewModel.previewWorkspaceTransition(nil)
                } label: {
                    Image(systemName: "nosign")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(activeTransition == nil ? VeyoTheme.accent : VeyoTheme.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("无转场")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(WorkspaceTransitionCategory.allCases) { category in
                            let isSelected = selectedCategory == category
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    selectedCategory = category
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    Text(category.displayName)
                                        .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textPrimary.opacity(0.85))

                                    Circle()
                                        .fill(isSelected ? VeyoTheme.accent : Color.clear)
                                        .frame(width: 4, height: 4)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.trailing, 12)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            // Effect Cards Strip (or Lightweight Cloud Catalog Placeholder)
            if selectedCategory == .cloud && currentCategoryEntries.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(VeyoTheme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("云端转场库（即将接入）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("按需拉取云端特效包，保持 App 轻量化并支持持续扩展")
                            .font(.system(size: 11))
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(height: 86)
                .background(VeyoTheme.controlSurface.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
                .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(currentCategoryEntries) { entry in
                            let isSelected = activeTransition?.effectID == entry.id
                            Button {
                                viewModel.previewWorkspaceTransition(entry)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? VeyoTheme.accent.opacity(0.18) : VeyoTheme.controlSurface)
                                            .frame(width: 58, height: 58)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border.opacity(0.8), lineWidth: isSelected ? 1.8 : 1)
                                            )

                                        Image(systemName: entry.symbolName)
                                            .font(.system(size: 22, weight: .medium))
                                            .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textPrimary)
                                    }

                                    Text(entry.name)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                                        .lineLimit(1)
                                        .frame(width: 62)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 86)
            }

            // Bottom Action Bar: [×] | [应用到全局] | [✓]
            HStack {
                Button {
                    withAnimation(.developPanelSpring) {
                        viewModel.cancelWorkspaceTransitionEdit()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 44, height: 34)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消")

                Spacer()

                Button {
                    viewModel.applyActiveWorkspaceTransitionToAll()
                } label: {
                    Text("应用到全局")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.workspaceTimeline.clips.count < 2)

                Spacer()

                Button {
                    withAnimation(.developPanelSpring) {
                        viewModel.commitWorkspaceTransitionEdit()
                    }
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(width: 44, height: 34)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("确认")
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 10)
            .background(VeyoTheme.surface.opacity(0.95))
        }
        .padding(.top, 8)
        .background(VeyoTheme.canvas)
        .onAppear {
            if let activeID = activeTransition?.effectID,
               let entry = WorkspaceTransitionCatalog.entry(for: activeID, cloudEntries: viewModel.cloudTransitionEntries) {
                selectedCategory = entry.category
            }
        }
    }
}

// MARK: - Add / Replace Clips Sheet

struct WorkspaceAddClipsSheet: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: [UUID] = []
    @State private var mediaFilter: MediaTypeFilter = .all

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var filteredCandidates: [MediaBinItem] {
        viewModel.workspaceMediaCandidates.filter { item in
            switch mediaFilter {
            case .all: return true
            case .video: return item.assetType == .video
            case .photo: return item.assetType == .photo
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("素材类型", selection: $mediaFilter) {
                    Text("全部").tag(MediaTypeFilter.all)
                    Text("视频").tag(MediaTypeFilter.video)
                    Text("照片").tag(MediaTypeFilter.photo)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

                if filteredCandidates.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 32))
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text("相册中暂无可用素材")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("请先在 Media Bin 导入视频或图片素材，原片与已调色素材均可直接加入时间线。")
                            .font(.system(size: 12))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(filteredCandidates) { item in
                                let orderIndex = selectedIDs.firstIndex(of: item.id)
                                let isEdited = viewModel.isWorkspaceItemEdited(item)

                                Button {
                                    if viewModel.isReplacingWorkspaceClip {
                                        viewModel.replaceSelectedWorkspaceClip(with: item.id)
                                        dismiss()
                                    } else if let idx = orderIndex {
                                        selectedIDs.remove(at: idx)
                                    } else {
                                        selectedIDs.append(item.id)
                                    }
                                } label: {
                                    ZStack(alignment: .topTrailing) {
                                        Group {
                                            if let img = viewModel.thumbnails[item.id] {
                                                Image(uiImage: img)
                                                    .resizable()
                                                    .scaledToFill()
                                            } else {
                                                Rectangle().fill(VeyoTheme.controlSurface)
                                            }
                                        }
                                        .frame(height: 92)
                                        .frame(maxWidth: .infinity)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                        HStack(spacing: 4) {
                                            if item.assetType == .photo {
                                                Text("照片")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(Color.black.opacity(0.65), in: Capsule())
                                            }
                                            if isEdited {
                                                Text("已调色")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(VeyoTheme.onAccent)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(VeyoTheme.accent, in: Capsule())
                                            }
                                            Spacer()
                                        }
                                        .padding(5)

                                        if let orderIndex {
                                            Text("\(orderIndex + 1)")
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(VeyoTheme.onAccent)
                                                .frame(width: 22, height: 22)
                                                .background(VeyoTheme.accent, in: Circle())
                                                .padding(5)
                                        }

                                        VStack {
                                            Spacer()
                                            HStack {
                                                Text(item.filename)
                                                    .font(.system(size: 9, weight: .medium))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                Spacer()
                                                if item.assetType == .photo {
                                                    Text("3.0s")
                                                        .font(.system(size: 9, design: .monospaced))
                                                        .foregroundStyle(.white.opacity(0.9))
                                                } else if let dur = item.metadata?.durationSeconds {
                                                    Text(VideoClipMetadata.formatDuration(dur))
                                                        .font(.system(size: 9, design: .monospaced))
                                                        .foregroundStyle(.white.opacity(0.9))
                                                }
                                            }
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 4)
                                            .background(Color.black.opacity(0.55))
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(orderIndex != nil ? VeyoTheme.accent : Color.clear, lineWidth: 2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                    }
                }
            }
            .background(VeyoTheme.canvas)
            .navigationTitle(viewModel.isReplacingWorkspaceClip ? "替换当前片段" : "添加素材")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                if !viewModel.isReplacingWorkspaceClip {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加(\(selectedIDs.count))") {
                            viewModel.appendMediaItemsToWorkspace(selectedIDs)
                            dismiss()
                        }
                        .disabled(selectedIDs.isEmpty)
                    }
                }
            }
        }
    }
}

// MARK: - Workspace Multi-Clip Export Sheet

struct WorkspaceExportSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isShowingShareSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // Summary Card
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("时间线拼接导出")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("共 \(viewModel.workspaceTimeline.clips.count) 个片段 · 总时长 \(VideoClipMetadata.formatDuration(viewModel.workspaceTotalDuration))")
                            .font(.system(size: 12))
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    Spacer()
                    Text(viewModel.exportConfig.videoSummaryText)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .padding(14)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                // Preset Picker
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ExportPresetKind.builtInPresets) { kind in
                            let active = viewModel.exportConfig.presetKind == kind
                            Button {
                                viewModel.selectExportPresetKind(kind)
                            } label: {
                                Text(kind.videoShortTitle)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(active ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                            }
                        }
                    }
                }

                if viewModel.isExportingWorkspace, let progress = viewModel.workspaceExportProgress {
                    VStack(spacing: 8) {
                        ProgressView(value: progress.fraction)
                            .tint(VeyoTheme.accent)
                        HStack {
                            Text("正在逐帧套用调色并合成成片...")
                                .font(.system(size: 12))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            Text("\(Int(round(progress.fraction * 100)))%")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                    }
                    .padding(14)
                    .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if let error = viewModel.workspaceExportErrorMessage {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(VeyoTheme.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer()

                if let url = viewModel.workspaceExportedURL {
                    HStack(spacing: 12) {
                        Button {
                            viewModel.saveExportedWorkspaceVideoToPhotos()
                        } label: {
                            Label(viewModel.workspaceSavedToPhotosSuccess ? "已保存到相册" : "保存到相册", systemImage: viewModel.workspaceSavedToPhotosSuccess ? "checkmark.circle.fill" : "square.and.arrow.down")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(VeyoTheme.onAccent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .disabled(viewModel.workspaceSavedToPhotosSuccess)

                        Button {
                            isShowingShareSheet = true
                        } label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .sheet(isPresented: $isShowingShareSheet) {
                        ShareSheetView(items: [url])
                    }
                } else if viewModel.isExportingWorkspace {
                    Button(role: .destructive) {
                        viewModel.cancelWorkspaceExport()
                    } label: {
                        Text("取消导出")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        viewModel.startWorkspaceExport()
                    } label: {
                        Label("开始导出时间线成片", systemImage: "film")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(16)
            .background(VeyoTheme.canvas)
            .navigationTitle("导出时间线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if viewModel.isExportingWorkspace {
                            viewModel.cancelWorkspaceExport()
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Video Workflow Final Deliver / Export Page

struct VideoWorkflowExportView: View {
    @Bindable var viewModel: DarkroomViewModel
    @AppStorage("veyo.landscape.export.rightRatio") private var landscapeRightPanelRatio: Double = 0.42
    @State private var isShowingShareSheet = false
    @State private var isScrubbingPreview = false
    @State private var localScrubSeconds: Double = 0

    private let defaultLandscapeRightRatio: Double = 0.42

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            if isLandscape {
                landscapeExportLayout(size: geo.size)
            } else {
                portraitExportLayout
            }
        }
        .background(VeyoTheme.canvas)
        .onAppear {
            if !viewModel.workspaceTimeline.clips.isEmpty, viewModel.selectedWorkspaceClipID == nil {
                viewModel.prepareWorkspaceOnEnter()
            } else {
                viewModel.renderer?.forceRedraw()
            }
        }
        .onDisappear {
            viewModel.pauseWorkspacePlayback()
        }
    }

    // MARK: - Portrait Layout

    private var portraitExportLayout: some View {
        VStack(spacing: 0) {
            finalPreviewMonitor(isLandscape: false)
                .frame(height: 248)
                .padding(.horizontal, 12)
                .padding(.top, 6)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    presetsSection(compact: false)
                    videoParametersCard(compact: false)
                    filenameCard(compact: false)
                    exportErrorBanner
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 18)
            }

            stickyDeliveryFooter(isLandscape: false)
        }
    }

    // MARK: - Landscape Studio Export Layout

    private func landscapeExportLayout(size: CGSize) -> some View {
        let innerWidth = max(320, size.width - 12)
        let splitSpan = max(240, innerWidth - 12)
        let minRatio = Double(min(272 / splitSpan, 0.48))
        let maxRatio = Double(max(minRatio, min(0.56, (splitSpan - 260) / splitSpan)))
        let clampedRatio = min(max(landscapeRightPanelRatio, minRatio), maxRatio)
        let rightPanelWidth = splitSpan * CGFloat(clampedRatio)

        return HStack(spacing: 0) {
            finalPreviewMonitor(isLandscape: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            LandscapeSplitHandle(
                axis: .vertical,
                ratio: $landscapeRightPanelRatio,
                defaultRatio: defaultLandscapeRightRatio,
                range: minRatio...maxRatio,
                totalSpan: splitSpan,
                inverted: true,
                coordinateSpaceName: "exportLandscapeSplit"
            )
            .zIndex(20)

            landscapeRightInspectorPanel
                .frame(width: rightPanelWidth)
                .frame(maxHeight: .infinity)
        }
        .coordinateSpace(name: "exportLandscapeSplit")
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private var landscapeRightInspectorPanel: some View {
        VStack(spacing: 0) {
            // Compact Studio Header
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("成片导出")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }

                Spacer(minLength: 4)

                Text("MP4 · 预估 \(viewModel.workspaceEstimatedFileSizeText)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle()
                .fill(VeyoTheme.border.opacity(0.65))
                .frame(height: 0.75)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    presetsSection(compact: true)
                    videoParametersCard(compact: true)
                    filenameCard(compact: true)
                    exportErrorBanner
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            stickyDeliveryFooter(isLandscape: true)
        }
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var exportErrorBanner: some View {
        if let error = viewModel.workspaceExportErrorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(VeyoTheme.destructive)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.destructive)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(VeyoTheme.destructive.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - Final Preview Monitor

    private func finalPreviewMonitor(isLandscape: Bool) -> some View {
        ZStack {
            Color.black

            if viewModel.workspaceTimeline.clips.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text("时间线暂无片段")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("请先在 Workspace 中添加并编排视频或图片，完成后即可在此预览并导出 Final 成片。")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button {
                        viewModel.switchTab(to: .workspace)
                    } label: {
                        Label("前往 Workspace 编排", systemImage: "slider.horizontal.below.rectangle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ZStack {
                    if let renderer = viewModel.renderer {
                        MetalPreviewView(renderer: renderer)
                            .opacity(viewModel.workspaceActivePhotoImage == nil ? 1 : 0)
                    }
                    if let photoImg = viewModel.workspaceActivePhotoImage {
                        Image(uiImage: photoImg)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.toggleWorkspacePlayback()
                }
            }

            // Top floating HUD + Bottom playback scrubber
            VStack {
                if isLandscape {
                    HStack(spacing: 6) {
                        DevelopLandscapeTabSwitcher(
                            activeTab: viewModel.activeTab,
                            availableTabs: viewModel.availableWorkspaceTabs,
                            onSelect: { viewModel.switchTab(to: $0) }
                        )

                        if !viewModel.workspaceTimeline.clips.isEmpty {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(VeyoTheme.accent)
                                    .frame(width: 6, height: 6)
                                Text("Final · \(viewModel.workspaceTimeline.clips.count) 片段")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                        }

                        Spacer(minLength: 4)

                        Text("\(viewModel.exportConfig.videoResolution.shortName) · \(viewModel.exportConfig.videoFrameRate.shortName) · \(viewModel.exportConfig.videoCodec.shortName)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))

                        Button {
                            OrientationManager.shared.toggleManualLandscape(currentlyLandscape: true)
                        } label: {
                            Image(systemName: "rectangle.portrait.rotate")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(VeyoTheme.accent)
                                .frame(width: 28, height: 28)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("切换竖屏")
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                } else if !viewModel.workspaceTimeline.clips.isEmpty {
                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(VeyoTheme.accent)
                                .frame(width: 6, height: 6)
                            Text("Final 预览 · \(viewModel.workspaceTimeline.clips.count) 片段")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: Capsule())

                        Spacer()

                        Text("\(viewModel.exportConfig.videoResolution.shortName) · \(viewModel.exportConfig.videoFrameRate.shortName) · \(viewModel.exportConfig.videoCodec.shortName)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule())

                        Button {
                            OrientationManager.shared.toggleManualLandscape(currentlyLandscape: false)
                        } label: {
                            Image(systemName: "rectangle.landscape.rotate")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 26, height: 26)
                                .background(.black.opacity(0.6), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("横屏导出")
                    }
                    .padding(10)
                }

                Spacer()

                if !viewModel.workspaceTimeline.clips.isEmpty {
                    // Compact playback bar at bottom of monitor
                    HStack(spacing: 10) {
                        Button {
                            viewModel.toggleWorkspacePlayback()
                        } label: {
                            Image(systemName: viewModel.isWorkspacePlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Slider(
                            value: Binding(
                                get: {
                                    isScrubbingPreview
                                        ? localScrubSeconds
                                        : min(viewModel.workspacePlayheadSeconds, max(0.1, viewModel.workspaceTotalDuration))
                                },
                                set: { newVal in
                                    localScrubSeconds = newVal
                                    viewModel.seekWorkspace(to: newVal, accurate: false)
                                }
                            ),
                            in: 0...max(0.1, viewModel.workspaceTotalDuration),
                            onEditingChanged: { editing in
                                isScrubbingPreview = editing
                                if editing {
                                    if viewModel.isWorkspacePlaying {
                                        viewModel.pauseWorkspacePlayback()
                                    }
                                    localScrubSeconds = viewModel.workspacePlayheadSeconds
                                } else {
                                    viewModel.seekWorkspace(to: localScrubSeconds, accurate: true)
                                }
                            }
                        )
                        .tint(VeyoTheme.accent)

                        Text("\(formatMMSS(isScrubbingPreview ? localScrubSeconds : viewModel.workspacePlayheadSeconds)) / \(formatMMSS(viewModel.workspaceTotalDuration))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(minWidth: 78, alignment: .trailing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, isLandscape ? 7 : 8)
                    .background(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border.opacity(0.75), lineWidth: 1)
        )
    }

    // MARK: - Quick Delivery Presets

    private func presetsSection(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack {
                Text("交付预设")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                Spacer()
                if viewModel.exportConfig.presetKind == .custom {
                    Text("自定义参数")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                }
            }

            HStack(spacing: compact ? 6 : 8) {
                ForEach(ExportPresetKind.builtInPresets) { kind in
                    let active = viewModel.exportConfig.presetKind == kind
                    Button {
                        viewModel.selectExportPresetKind(kind)
                        viewModel.resetWorkspaceExportResult()
                    } label: {
                        Text(kind.videoShortTitle)
                            .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, compact ? 7 : 8)
                            .background(
                                active ? VeyoTheme.accent : (compact ? VeyoTheme.canvas.opacity(0.6) : VeyoTheme.surface),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(active ? VeyoTheme.accent : VeyoTheme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Core Video Parameters Card

    private func videoParametersCard(compact: Bool) -> some View {
        VStack(spacing: compact ? 9 : 12) {
            parameterRow(title: "分辨率", compact: compact) {
                HStack(spacing: compact ? 4 : 6) {
                    ForEach(ExportResolution.allCases) { res in
                        optionPill(
                            title: res.shortName,
                            selected: viewModel.exportConfig.videoResolution == res,
                            compact: compact
                        ) {
                            viewModel.updateExportConfig { $0.videoResolution = res }
                            viewModel.resetWorkspaceExportResult()
                        }
                    }
                }
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            parameterRow(title: "帧率", compact: compact) {
                HStack(spacing: compact ? 4 : 6) {
                    ForEach(ExportVideoFrameRate.allCases) { fps in
                        optionPill(
                            title: fps.shortName,
                            selected: viewModel.exportConfig.videoFrameRate == fps,
                            compact: compact
                        ) {
                            viewModel.updateExportConfig { $0.videoFrameRate = fps }
                            viewModel.resetWorkspaceExportResult()
                        }
                    }
                }
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            parameterRow(title: "编码格式", compact: compact) {
                HStack(spacing: compact ? 4 : 6) {
                    ForEach(ExportVideoCodec.allCases) { codec in
                        optionPill(
                            title: codec.shortName,
                            selected: viewModel.exportConfig.videoCodec == codec,
                            compact: compact
                        ) {
                            viewModel.updateExportConfig { $0.videoCodec = codec }
                            viewModel.resetWorkspaceExportResult()
                        }
                    }
                }
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            parameterRow(title: "画质档位", compact: compact) {
                HStack(spacing: compact ? 4 : 6) {
                    ForEach(ExportVideoQuality.allCases) { quality in
                        optionPill(
                            title: quality.displayName,
                            selected: viewModel.exportConfig.videoQuality == quality,
                            compact: compact
                        ) {
                            viewModel.updateExportConfig { $0.videoQuality = quality }
                            viewModel.resetWorkspaceExportResult()
                        }
                    }
                }
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("包含音频 (AAC)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    if !compact {
                        Text("保留时间线各片段的音量与变速混音")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { viewModel.exportConfig.videoIncludeAudio },
                    set: { newVal in
                        viewModel.updateExportConfig { $0.videoIncludeAudio = newVal }
                        viewModel.resetWorkspaceExportResult()
                    }
                ))
                .labelsHidden()
                .tint(VeyoTheme.accent)
            }
        }
        .padding(compact ? 10 : 14)
        .background(compact ? VeyoTheme.canvas.opacity(0.5) : VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border.opacity(compact ? 0.75 : 1), lineWidth: 1)
        )
    }

    private func parameterRow<Content: View>(title: String, compact: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            Text(title)
                .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)
                .frame(width: compact ? 46 : 56, alignment: .leading)
            Spacer(minLength: 2)
            ScrollView(.horizontal, showsIndicators: false) {
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func optionPill(title: String, selected: Bool, compact: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(selected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                .padding(.horizontal, compact ? 8 : 10)
                .padding(.vertical, compact ? 5 : 6)
                .background(selected ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Output Filename Card

    private func filenameCard(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            Text("成片名称")
                .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)
                .frame(width: compact ? 48 : 56, alignment: .leading)

            TextField("输入导出文件名", text: $viewModel.workspaceExportFilename)
                .font(compact ? .caption : .subheadline)
                .foregroundStyle(VeyoTheme.textPrimary)
                .textFieldStyle(.plain)
                .submitLabel(.done)

            Text(".mp4")
                .font(.caption2.monospaced())
                .foregroundStyle(VeyoTheme.textMuted)
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, compact ? 9 : 12)
        .background(compact ? VeyoTheme.canvas.opacity(0.5) : VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(VeyoTheme.border.opacity(compact ? 0.75 : 1), lineWidth: 1)
        )
    }

    // MARK: - Bottom Sticky Delivery Footer

    private func stickyDeliveryFooter(isLandscape: Bool) -> some View {
        VStack(spacing: isLandscape ? 8 : 10) {
            if viewModel.isExportingWorkspace, let progress = viewModel.workspaceExportProgress {
                VStack(spacing: 6) {
                    ProgressView(value: progress.fraction)
                        .tint(VeyoTheme.accent)
                    HStack {
                        Text("正在逐帧渲染并封装成片 · \(progress.framesCompleted) 帧")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(round(progress.fraction * 100)))%")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                    }
                }

                Button(role: .destructive) {
                    viewModel.cancelWorkspaceExport()
                } label: {
                    Text("取消导出")
                        .font((isLandscape ? Font.caption : Font.subheadline).weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, isLandscape ? 8 : 11)
                }
                .buttonStyle(.bordered)
            } else if let url = viewModel.workspaceExportedURL {
                HStack(spacing: 8) {
                    Button {
                        viewModel.saveExportedWorkspaceVideoToPhotos()
                    } label: {
                        Label(
                            viewModel.workspaceSavedToPhotosSuccess ? "已保存" : "保存到相册",
                            systemImage: viewModel.workspaceSavedToPhotosSuccess ? "checkmark.circle.fill" : "square.and.arrow.down"
                        )
                        .font((isLandscape ? Font.caption : Font.subheadline).weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, isLandscape ? 10 : 12)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.workspaceSavedToPhotosSuccess)

                    Button {
                        isShowingShareSheet = true
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .font((isLandscape ? Font.caption : Font.subheadline).weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, isLandscape ? 14 : 18)
                            .padding(.vertical, isLandscape ? 10 : 12)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.resetWorkspaceExportResult()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: isLandscape ? 38 : 44, height: isLandscape ? 38 : 44)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .sheet(isPresented: $isShowingShareSheet) {
                    ShareSheetView(items: [url])
                }
            } else {
                if !isLandscape {
                    HStack {
                        Text("MP4 · \(viewModel.exportConfig.videoSummaryText)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text("预估 \(viewModel.workspaceEstimatedFileSizeText)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                    }
                }

                Button {
                    viewModel.startWorkspaceExport()
                } label: {
                    Label("导出 Final 成片", systemImage: "film")
                        .font((isLandscape ? Font.caption : Font.subheadline).weight(.bold))
                        .foregroundStyle(viewModel.workspaceTimeline.clips.isEmpty ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, isLandscape ? 10 : 13)
                        .background(
                            viewModel.workspaceTimeline.clips.isEmpty ? VeyoTheme.controlSurface : VeyoTheme.accent,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(viewModel.workspaceTimeline.clips.isEmpty)
            }
        }
        .padding(.horizontal, isLandscape ? 10 : 14)
        .padding(.top, isLandscape ? 8 : 10)
        .padding(.bottom, isLandscape ? 10 : 12)
        .background(VeyoTheme.surface.opacity(0.98))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VeyoTheme.border)
                .frame(height: 0.5)
        }
    }

    private func formatMMSS(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let m = clamped / 60
        let s = clamped % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Workspace T1 Text / Subtitle Editor Sheet

struct WorkspaceTextEditorSheet: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var text: String = ""
    @State private var startSeconds: Double = 0
    @State private var durationSeconds: Double = 3.0
    @State private var fontSize: Double = 44
    @State private var colorHex: String = "#FFFFFF"
    @State private var normalizedY: Double = 0.84
    @State private var hasBackground: Bool = true

    private let colorPresets: [(name: String, hex: String, color: Color)] = [
        ("白", "#FFFFFF", .white),
        ("暖黄", "#FFD666", Color(red: 1.0, green: 0.84, blue: 0.40)),
        ("青蓝", "#5CE1E6", Color(red: 0.36, green: 0.88, blue: 0.90)),
        ("珊瑚", "#FF7A7A", Color(red: 1.0, green: 0.48, blue: 0.48)),
        ("纯黑", "#111111", Color(white: 0.08))
    ]

    private var editingItem: WorkspaceTextOverlayItem? {
        viewModel.selectedWorkspaceTextItem
    }

    private var totalDuration: Double {
        max(0.5, viewModel.workspaceTotalDuration)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("字幕 / 标题内容")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                        TextField("输入字幕或标题文字…", text: $text, axis: .vertical)
                            .lineLimit(2...4)
                            .padding(12)
                            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("开始时间")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            Text(String(format: "%.1fs", startSeconds))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                        Slider(value: $startSeconds, in: 0...max(0.2, totalDuration - 0.2), step: 0.1)
                            .tint(VeyoTheme.accent)

                        HStack {
                            Text("持续时长")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            Text(String(format: "%.1fs", durationSeconds))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                        Slider(value: $durationSeconds, in: 0.3...max(0.5, totalDuration - startSeconds), step: 0.1)
                            .tint(VeyoTheme.accent)
                    }
                    .padding(12)
                    .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("字号")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            Text("\(Int(fontSize.rounded())) pt")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                        Slider(value: $fontSize, in: 22...84, step: 2)
                            .tint(VeyoTheme.accent)

                        HStack(spacing: 8) {
                            Text("位置")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            positionChip("顶部", y: 0.16)
                            positionChip("居中", y: 0.50)
                            positionChip("底部", y: 0.84)
                        }

                        HStack(spacing: 10) {
                            Text("颜色")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            ForEach(colorPresets, id: \.hex) { preset in
                                Button {
                                    colorHex = preset.hex
                                } label: {
                                    Circle()
                                        .fill(preset.color)
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            Circle()
                                                .stroke(colorHex == preset.hex ? VeyoTheme.accent : Color.white.opacity(0.25), lineWidth: colorHex == preset.hex ? 2.5 : 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle(isOn: $hasBackground) {
                            Text("半透明黑底胶囊（提升可读性）")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(VeyoTheme.textPrimary)
                        }
                        .tint(VeyoTheme.accent)
                    }
                    .padding(12)
                    .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if let existing = editingItem {
                        Button(role: .destructive) {
                            viewModel.deleteWorkspaceTextOverlay(id: existing.id)
                            dismiss()
                        } label: {
                            Label("删除此字幕", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(VeyoTheme.canvas)
            .navigationTitle(editingItem == nil ? "添加文字字幕" : "编辑文字字幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editingItem == nil ? "添加" : "保存") {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        if let existing = editingItem {
                            viewModel.updateWorkspaceTextOverlay(id: existing.id) { item in
                                item.text = trimmed
                                item.startSeconds = startSeconds
                                item.durationSeconds = durationSeconds
                                item.fontSize = fontSize
                                item.colorHex = colorHex
                                item.normalizedY = normalizedY
                                item.hasBackground = hasBackground
                            }
                        } else {
                            viewModel.addWorkspaceTextOverlay(
                                text: trimmed,
                                startSeconds: startSeconds,
                                durationSeconds: durationSeconds,
                                fontSize: fontSize,
                                colorHex: colorHex,
                                normalizedY: normalizedY,
                                hasBackground: hasBackground
                            )
                        }
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let existing = editingItem {
                    text = existing.text
                    startSeconds = existing.startSeconds
                    durationSeconds = existing.durationSeconds
                    fontSize = existing.fontSize
                    colorHex = existing.colorHex
                    normalizedY = existing.normalizedY
                    hasBackground = existing.hasBackground
                } else {
                    text = ""
                    startSeconds = min(viewModel.workspacePlayheadSeconds, max(0, totalDuration - 0.3))
                    durationSeconds = min(3.0, max(0.3, totalDuration - startSeconds))
                    fontSize = 44
                    colorHex = "#FFFFFF"
                    normalizedY = 0.84
                    hasBackground = true
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func positionChip(_ title: String, y: Double) -> some View {
        let isSelected = abs(normalizedY - y) < 0.05
        return Button {
            normalizedY = y
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

