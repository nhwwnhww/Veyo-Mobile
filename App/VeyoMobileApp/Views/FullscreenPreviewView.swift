import SwiftUI
import VeyoMobileCore
import VeyoVideoEngine

/// Pure-black borderless fullscreen preview supporting auto-rotation, pinch-zoom (photo),
/// video playback scrubbing, tap-to-toggle chrome, swipe-down exit, and left/right clip navigation.
struct FullscreenPreviewView: View {
    @Bindable var viewModel: DarkroomViewModel

    @State private var areControlsVisible = true
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var pagingOffset: CGFloat = 0
    @State private var isAnimatingPageCommit = false
    @State private var videoDragAxisLocked = false

    var body: some View {
        ZStack {
            VeyoTheme.fullscreenCanvas
                .ignoresSafeArea()

            mediaContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()

            if areControlsVisible {
                floatingControlsOverlay
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!areControlsVisible)
        .persistentSystemOverlays(areControlsVisible ? .automatic : .hidden)
        .onChange(of: viewModel.selectedClipID) { _, _ in
            resetZoomAndPan()
            if !isAnimatingPageCommit {
                pagingOffset = 0
            }
            videoDragAxisLocked = false
        }
        .onDisappear {
            if !viewModel.isFullscreenPreviewPresented {
                OrientationManager.shared.setAllowLandscape(false)
            }
        }
    }

    // MARK: - Media Surface

    @ViewBuilder
    private var mediaContent: some View {
        GeometryReader { proxy in
            let pageStep = proxy.size.width + DevelopPagingPhysics.pageSpacing

            ZStack {
                VeyoTheme.fullscreenCanvas

                if let prevItem = viewModel.previousMediaItem, pagingOffset > 0.5 {
                    DevelopNeighborPreviewCard(
                        item: prevItem,
                        image: viewModel.developPreviewImage(for: prevItem.id),
                        padding: 0,
                        backgroundColor: VeyoTheme.fullscreenCanvas
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .offset(x: pagingOffset - pageStep)
                }

                currentFullscreenSlot(containerSize: proxy.size)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .offset(x: pagingOffset)

                if let nextItem = viewModel.nextMediaItem, pagingOffset < -0.5 {
                    DevelopNeighborPreviewCard(
                        item: nextItem,
                        image: viewModel.developPreviewImage(for: nextItem.id),
                        padding: 0,
                        backgroundColor: VeyoTheme.fullscreenCanvas
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .offset(x: pagingOffset + pageStep)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func currentFullscreenSlot(containerSize: CGSize) -> some View {
        if viewModel.activeClipAvailability == .missing {
            VStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 38))
                    .foregroundStyle(VeyoTheme.warningAmber)
                Text("外接储存已断开 / 媒体离线")
                    .font(.headline)
                    .foregroundStyle(VeyoTheme.textPrimary)
                Button {
                    viewModel.exitFullscreenPreview()
                } label: {
                    Text("退出全屏")
                        .foregroundStyle(VeyoTheme.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
            }
            .padding(24)
            .contentShape(Rectangle())
            .gesture(videoPagingAndDismissGesture(canvasWidth: containerSize.width))
        } else if viewModel.activeAssetType == .photo {
            photoSurface(containerSize: containerSize)
        } else if viewModel.isTransitioningVideoFrame {
            ZStack {
                VeyoTheme.fullscreenCanvas
                if let clipID = viewModel.selectedClipID,
                   let poster = viewModel.developPreviewImage(for: clipID) {
                    Image(uiImage: poster)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView()
                        .tint(VeyoTheme.accent)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    areControlsVisible.toggle()
                }
            }
            .gesture(videoPagingAndDismissGesture(canvasWidth: containerSize.width))
        } else if viewModel.hasPlayableVideo, let renderer = viewModel.renderer {
            MetalPreviewView(renderer: renderer)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        areControlsVisible.toggle()
                    }
                }
                .gesture(videoPagingAndDismissGesture(canvasWidth: containerSize.width))
        } else {
            ProgressView()
                .tint(VeyoTheme.accent)
                .contentShape(Rectangle())
                .gesture(videoPagingAndDismissGesture(canvasWidth: containerSize.width))
        }
    }

    private func photoSurface(containerSize: CGSize) -> some View {
        ZStack {
            VeyoTheme.fullscreenCanvas

            if let image = viewModel.activePhotoPreviewImage {
                let imageRect = aspectFitRect(imageSize: image.size, in: containerSize)
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: imageRect.width, height: imageRect.height)
                    .position(x: imageRect.midX, y: imageRect.midY)
                    .scaleEffect(zoomScale)
                    .offset(panOffset)

                PhotoCanvasGestureView(
                    zoomScale: $zoomScale,
                    lastZoomScale: $lastZoomScale,
                    panOffset: $panOffset,
                    lastPanOffset: $lastPanOffset,
                    containerSize: containerSize,
                    imageRect: imageRect,
                    hasPrevious: viewModel.hasPreviousMediaItem,
                    hasNext: viewModel.hasNextMediaItem,
                    isPagingDisabled: isAnimatingPageCommit,
                    onPagingChanged: { dampedX in
                        pagingOffset = dampedX
                    },
                    onPagingEnded: { rawX, velocityX in
                        let predictedX = rawX + velocityX * DevelopPagingPhysics.flickLookaheadSeconds
                        commitFullscreenPaging(rawX: rawX, predictedX: predictedX, canvasWidth: containerSize.width)
                    },
                    onSingleTap: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            areControlsVisible.toggle()
                        }
                    },
                    onSwipeDownDismiss: {
                        viewModel.exitFullscreenPreview()
                    }
                )
                .frame(width: containerSize.width, height: containerSize.height)
            } else {
                ProgressView()
                    .tint(VeyoTheme.accent)
                    .frame(width: containerSize.width, height: containerSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            areControlsVisible.toggle()
                        }
                    }
                    .gesture(videoPagingAndDismissGesture(canvasWidth: containerSize.width))
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .clipped()
    }

    private func videoPagingAndDismissGesture(canvasWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !isAnimatingPageCommit else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if !videoDragAxisLocked {
                    let dist = hypot(dx, dy)
                    guard dist > 8 else { return }
                    if abs(dx) > abs(dy) * 1.15 {
                        videoDragAxisLocked = true
                    } else {
                        return
                    }
                }
                pagingOffset = DevelopPagingPhysics.dampedOffset(
                    rawX: dx,
                    hasPrevious: viewModel.hasPreviousMediaItem,
                    hasNext: viewModel.hasNextMediaItem
                )
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if videoDragAxisLocked {
                    videoDragAxisLocked = false
                    commitFullscreenPaging(
                        rawX: dx,
                        predictedX: value.predictedEndTranslation.width,
                        canvasWidth: canvasWidth
                    )
                } else if dy > 90 && abs(dy) > abs(dx) * 1.4 {
                    viewModel.exitFullscreenPreview()
                }
            }
    }

    private func commitFullscreenPaging(rawX: CGFloat, predictedX: CGFloat, canvasWidth: CGFloat) {
        let dir = DevelopPagingPhysics.commitDirection(
            rawX: rawX,
            predictedX: predictedX,
            canvasWidth: canvasWidth,
            hasPrevious: viewModel.hasPreviousMediaItem,
            hasNext: viewModel.hasNextMediaItem
        )

        guard dir != 0 else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                pagingOffset = 0
            }
            return
        }

        let targetOffset = dir > 0
            ? -(canvasWidth + DevelopPagingPhysics.pageSpacing)
            : (canvasWidth + DevelopPagingPhysics.pageSpacing)
        isAnimatingPageCommit = true

        withAnimation(.spring(response: 0.26, dampingFraction: 0.90), completionCriteria: .logicallyComplete) {
            pagingOffset = targetOffset
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                viewModel.navigateRelative(offset: dir)
                pagingOffset = 0
                resetZoomAndPan()
                isAnimatingPageCommit = false
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        let availW = max(10, container.width)
        let availH = max(10, container.height)
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGRect(x: 0, y: 0, width: availW, height: availH)
        }
        let scale = min(availW / imageSize.width, availH / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (container.width - w) * 0.5,
            y: (container.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private func resetZoomAndPan() {
        zoomScale = 1.0
        lastZoomScale = 1.0
        panOffset = .zero
        lastPanOffset = .zero
    }

    // MARK: - Floating Chrome (Safe-Area Aware)

    private var floatingControlsOverlay: some View {
        VStack(spacing: 0) {
            // Top Floating Bar
            HStack(spacing: 10) {
                Button {
                    viewModel.exitFullscreenPreview()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(VeyoTheme.surface.opacity(0.84), in: Circle())
                        .overlay(Circle().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Text(viewModel.selectedMediaItem?.filename ?? "")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.surface.opacity(0.84), in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))

                Spacer()

                if let posText = viewModel.currentMediaPositionText {
                    Text(posText)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.surface.opacity(0.84), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer()

            // Minimal Bottom Video Bar
            if viewModel.activeAssetType == .video && viewModel.hasPlayableVideo {
                minimalVideoControlBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private var minimalVideoControlBar: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(width: 32, height: 32)
                    .background(VeyoTheme.accent, in: Circle())
            }
            .buttonStyle(.plain)

            VeyoPrecisionSlider(
                value: Binding(
                    get: { min(max(0, viewModel.currentTimeSeconds), max(viewModel.durationSeconds, 0.01)) },
                    set: { viewModel.scrub(to: $0) }
                ),
                range: 0...max(viewModel.durationSeconds, 0.01),
                showsTicks: false,
                onEditingChanged: { editing in
                    if editing {
                        viewModel.beginScrubbing()
                    } else {
                        viewModel.endScrubbing(at: viewModel.currentTimeSeconds)
                    }
                }
            )

            Text("\(formatTimecode(viewModel.currentTimeSeconds)) / \(formatTimecode(viewModel.durationSeconds))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(VeyoTheme.textSecondary)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(VeyoTheme.surface.opacity(0.86), in: Capsule())
        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
    }

    private func formatTimecode(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
