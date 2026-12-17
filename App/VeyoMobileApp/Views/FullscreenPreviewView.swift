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

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.22)

    var body: some View {
        ZStack {
            Color.black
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
        if viewModel.activeClipAvailability == .missing {
            VStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 38))
                    .foregroundStyle(.red)
                Text("外接储存已断开 / 媒体离线")
                    .font(.headline)
                    .foregroundStyle(.white)
                Button("退出全屏") {
                    viewModel.exitFullscreenPreview()
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }
            .padding(24)
        } else if viewModel.activeAssetType == .photo {
            photoSurface
        } else if viewModel.hasPlayableVideo, let renderer = viewModel.renderer {
            MetalPreviewView(
                renderer: renderer,
                isBeforeAfterHeld: viewModel.isBeforeAfterHeld,
                showsBeforeAfterHint: false,
                onBeforeAfterChanged: { held in
                    viewModel.setBeforeAfterHeld(held)
                }
            )
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    areControlsVisible.toggle()
                }
            }
            .simultaneousGesture(unzoomedNavigationAndDismissGesture)
        } else {
            ProgressView()
                .tint(.white)
        }
    }

    private var photoSurface: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black

                if let image = viewModel.activePhotoPreviewImage {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                } else {
                    ProgressView()
                        .tint(.white)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(photoZoomAndSwipeGesture(containerSize: proxy.size))
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    resetZoomAndPan()
                }
            }
            .onTapGesture(count: 1) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    areControlsVisible.toggle()
                }
            }
            .onLongPressGesture(
                minimumDuration: 0.16,
                maximumDistance: 24,
                pressing: { pressing in
                    viewModel.setBeforeAfterHeld(pressing)
                },
                perform: {}
            )
        }
    }

    private var unzoomedNavigationAndDismissGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                handleNavigationOrDismissDrag(value.translation)
            }
    }

    private func photoZoomAndSwipeGesture(containerSize: CGSize) -> some Gesture {
        let magnify = MagnifyGesture()
            .onChanged { value in
                let next = min(max(lastZoomScale * value.magnification, 1.0), 5.0)
                zoomScale = next
                if next <= 1.01 {
                    panOffset = .zero
                }
            }
            .onEnded { _ in
                lastZoomScale = zoomScale
                if zoomScale <= 1.02 {
                    resetZoomAndPan()
                }
            }

        let drag = DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard zoomScale > 1.02 else { return }
                let maxX = containerSize.width * (zoomScale - 1.0) * 0.5
                let maxY = containerSize.height * (zoomScale - 1.0) * 0.5
                let tx = min(max(lastPanOffset.width + value.translation.width, -maxX), maxX)
                let ty = min(max(lastPanOffset.height + value.translation.height, -maxY), maxY)
                panOffset = CGSize(width: tx, height: ty)
            }
            .onEnded { value in
                if zoomScale > 1.02 {
                    lastPanOffset = panOffset
                } else {
                    handleNavigationOrDismissDrag(value.translation)
                }
            }

        return SimultaneousGesture(magnify, drag)
    }

    private func handleNavigationOrDismissDrag(_ translation: CGSize) {
        let dx = translation.width
        let dy = translation.height
        if dy > 90 && abs(dy) > abs(dx) * 1.4 {
            viewModel.exitFullscreenPreview()
        } else if abs(dx) > 60 && abs(dx) > abs(dy) * 1.5 {
            viewModel.navigateRelative(offset: dx < 0 ? 1 : -1)
        }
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
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.62), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)

                Text(viewModel.selectedMediaItem?.filename ?? "")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: Capsule())

                Spacer()

                if let posText = viewModel.currentMediaPositionText {
                    Text(posText)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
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
                    .foregroundStyle(.black)
                    .frame(width: 32, height: 32)
                    .background(accent, in: Circle())
            }
            .buttonStyle(.plain)

            Slider(
                value: Binding(
                    get: { min(max(0, viewModel.currentTimeSeconds), max(viewModel.durationSeconds, 0.01)) },
                    set: { viewModel.scrub(to: $0) }
                ),
                in: 0...max(viewModel.durationSeconds, 0.01),
                onEditingChanged: { editing in
                    if editing {
                        viewModel.beginScrubbing()
                    } else {
                        viewModel.endScrubbing(at: viewModel.currentTimeSeconds)
                    }
                }
            )
            .tint(accent)

            Text("\(formatTimecode(viewModel.currentTimeSeconds)) / \(formatTimecode(viewModel.durationSeconds))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.65), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private func formatTimecode(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
