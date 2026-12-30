@preconcurrency import AVFoundation
import CoreMedia
@preconcurrency import Photos
import SwiftUI
import UIKit
import VeyoMobileCore

/// Lightweight descriptor for an item displayed inside the full-screen swipeable album preview pager.
struct AlbumPreviewItem: Identifiable, Equatable, Sendable {
    let id: String
    let isVideo: Bool
    let durationSeconds: Double
    let captureDate: Date
    let filename: String?

    var formattedDuration: String? {
        guard isVideo, durationSeconds > 0 else { return nil }
        let total = Int(durationSeconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PreviewSendableImageBox: @unchecked Sendable {
    let image: UIImage?
}

private struct PreviewSendableAVAssetBox: @unchecked Sendable {
    let asset: AVAsset?
}

/// Full-screen album preview with horizontal swipe paging, 120Hz pinch-to-zoom (photos & videos),
/// double-tap zoom, inline selection toggle, and one-tap launch into ±15s Highlight Quick Trim.
struct AlbumMediaPreviewSheet: View {
    let items: [AlbumPreviewItem]
    let initialIndex: Int
    @Binding var selectedIDs: Set<String>
    @Bindable var viewModel: DarkroomViewModel
    let onLibraryMutated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var quickTrimSource: QuickVideoTrimSource?

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 HH:mm"
        return f
    }()

    init(
        items: [AlbumPreviewItem],
        initialIndex: Int,
        selectedIDs: Binding<Set<String>>,
        viewModel: DarkroomViewModel,
        onLibraryMutated: @escaping () -> Void
    ) {
        self.items = items
        self.initialIndex = initialIndex
        self._selectedIDs = selectedIDs
        self.viewModel = viewModel
        self.onLibraryMutated = onLibraryMutated
        let clamped = items.isEmpty ? 0 : min(max(0, initialIndex), items.count - 1)
        self._currentIndex = State(initialValue: clamped)
    }

    private var currentItem: AlbumPreviewItem? {
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if items.isEmpty {
                Text("暂无可预览的素材")
                    .font(.subheadline)
                    .foregroundStyle(VeyoTheme.textSecondary)
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        AlbumPreviewPageView(
                            item: item,
                            isActivePage: index == currentIndex,
                            onOpenQuickTrim: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                quickTrimSource = .photoLibrary(
                                    localIdentifier: item.id,
                                    filename: item.filename
                                )
                            }
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }

            // Floating top chrome (close, counter/date, selection toggle)
            VStack {
                topBar
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $quickTrimSource) { source in
            QuickVideoHighlightTrimSheet(source: source, viewModel: viewModel) { didMutate in
                if didMutate {
                    onLibraryMutated()
                    dismiss()
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer()

            if let item = currentItem {
                VStack(spacing: 2) {
                    Text("\(currentIndex + 1) / \(items.count)")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(.white)
                    Text(Self.dateFormatter.string(from: item.captureDate))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.78))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.5), in: Capsule())
            }

            Spacer()

            if let item = currentItem {
                let isSelected = selectedIDs.contains(item.id)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if isSelected {
                        selectedIDs.remove(item.id)
                    } else {
                        selectedIDs.insert(item.id)
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(isSelected ? VeyoTheme.accent : .white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }
}

// MARK: - Single Page (Photo or Video)

private struct AlbumPreviewPageView: View {
    let item: AlbumPreviewItem
    let isActivePage: Bool
    let onOpenQuickTrim: () -> Void

    var body: some View {
        if item.isVideo {
            AlbumZoomableVideoPage(
                item: item,
                isActivePage: isActivePage,
                onOpenQuickTrim: onOpenQuickTrim
            )
        } else {
            AlbumZoomablePhotoPage(item: item)
        }
    }
}

// MARK: - Zoomable Photo Page (UIScrollView 1x–6x Pinch + Double-Tap + Pan)

private struct AlbumZoomablePhotoPage: View {
    let item: AlbumPreviewItem

    @State private var loadedImage: UIImage?
    @State private var isLoading: Bool = true

    var body: some View {
        ZStack {
            if let loadedImage {
                ZoomableImageScrollView(image: loadedImage)
                    .ignoresSafeArea()
            } else if isLoading {
                ProgressView()
                    .tint(.white)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text("无法加载照片")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }
        }
        .task(id: item.id) {
            await loadHighResImage()
        }
    }

    private func loadHighResImage() async {
        isLoading = true
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let phAsset = fetch.firstObject else {
            isLoading = false
            return
        }

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast

        let targetSize = CGSize(width: 2400, height: 2400)
        let box = await withCheckedContinuation { (continuation: CheckedContinuation<PreviewSendableImageBox, Never>) in
            PHImageManager.default().requestImage(
                for: phAsset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                continuation.resume(returning: PreviewSendableImageBox(image: image))
            }
        }
        loadedImage = box.image
        isLoading = false
    }
}

private struct ZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.backgroundColor = .black
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        context.coordinator.scrollView = scrollView
        context.coordinator.zoomView = imageView
        return scrollView
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        if let imageView = context.coordinator.zoomView as? UIImageView, imageView.image !== image {
            imageView.image = image
            uiView.setZoomScale(1.0, animated: false)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var zoomView: UIView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            zoomView
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let zoomView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let targetScale: CGFloat = 2.6
                let point = gesture.location(in: zoomView)
                let size = CGSize(
                    width: scrollView.bounds.width / targetScale,
                    height: scrollView.bounds.height / targetScale
                )
                let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
                scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
            }
        }
    }
}

// MARK: - Zoomable Video Page (Pinch-to-Zoom + Scrub + Quick Highlight Trim Entry)

private struct AlbumZoomableVideoPage: View {
    let item: AlbumPreviewItem
    let isActivePage: Bool
    let onOpenQuickTrim: () -> Void

    @State private var player: AVPlayer?
    @State private var isLoading: Bool = true
    @State private var isPlaying: Bool = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            if let player {
                ZoomableVideoScrollView(player: player, onSingleTap: {
                    togglePlayPause()
                })
                .ignoresSafeArea()
                .overlay {
                    if !isPlaying {
                        Image(systemName: "play.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 60, height: 60)
                            .background(Color.black.opacity(0.55), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.24), lineWidth: 1))
                            .allowsHitTesting(false)
                    }
                }
            } else if isLoading {
                ProgressView()
                    .tint(.white)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "video.slash")
                        .font(.title2)
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text("无法加载视频")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            VStack {
                Spacer()
                bottomVideoControls
            }
        }
        .task(id: item.id) {
            await loadVideo()
        }
        .onChange(of: isActivePage) { _, active in
            if !active {
                pause()
            }
        }
        .onDisappear {
            teardown()
        }
    }

    private var bottomVideoControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    togglePlayPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)

                Slider(
                    value: Binding(
                        get: { currentTime },
                        set: { newSec in
                            currentTime = newSec
                            seek(to: newSec)
                        }
                    ),
                    in: 0...max(0.1, duration)
                )
                .tint(VeyoTheme.accent)

                Text("\(formatShort(currentTime)) / \(formatShort(duration))")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }

            Button {
                pause()
                onOpenQuickTrim()
            } label: {
                Label("高光快剪 · 存为新片段（±15s）", systemImage: "scissors")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(VeyoTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 22)
        .background(
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func loadVideo() async {
        teardown()
        isLoading = true
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let phAsset = fetch.firstObject else {
            isLoading = false
            return
        }

        let box = await withCheckedContinuation { (continuation: CheckedContinuation<PreviewSendableAVAssetBox, Never>) in
            let opts = PHVideoRequestOptions()
            opts.version = .current
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = true
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: opts) { avAsset, _, _ in
                continuation.resume(returning: PreviewSendableAVAssetBox(asset: avAsset))
            }
        }

        guard let avAsset = box.asset else {
            isLoading = false
            return
        }

        let loadedDur = (try? await avAsset.load(.duration).seconds) ?? phAsset.duration
        duration = (loadedDur.isFinite && loadedDur > 0) ? loadedDur : max(0, phAsset.duration)
        currentTime = 0

        let playerItem = AVPlayerItem(asset: avAsset)
        let newPlayer = AVPlayer(playerItem: playerItem)
        newPlayer.actionAtItemEnd = .pause
        player = newPlayer

        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { cmTime in
            let sec = cmTime.seconds
            Task { @MainActor in
                if sec.isFinite {
                    currentTime = min(max(0, sec), max(0, duration))
                }
                isPlaying = (newPlayer.rate) > 0.01
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { _ in
            Task { @MainActor in
                isPlaying = false
            }
        }

        isLoading = false
    }

    private func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0.2 && currentTime >= duration - 0.1 {
                seek(to: 0)
            }
            player.play()
            isPlaying = true
        }
    }

    private func pause() {
        player?.pause()
        isPlaying = false
    }

    private func seek(to seconds: Double) {
        guard let player else { return }
        let cm = CMTime(seconds: min(max(0, seconds), max(0, duration)), preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func teardown() {
        if let token = timeObserver {
            player?.removeTimeObserver(token)
            timeObserver = nil
        }
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        player?.pause()
        player = nil
        isPlaying = false
    }

    private func formatShort(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let total = Int(clamped.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct ZoomableVideoScrollView: UIViewRepresentable {
    let player: AVPlayer
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.backgroundColor = .black
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never

        let container = PlayerLayerView()
        container.backgroundColor = .black
        container.playerLayer.videoGravity = .resizeAspect
        container.playerLayer.player = player
        container.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(container)

        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            container.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            container.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            container.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            container.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.scrollView = scrollView
        context.coordinator.zoomView = container
        return scrollView
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        if let container = context.coordinator.zoomView as? PlayerLayerView,
           container.playerLayer.player !== player {
            container.playerLayer.player = player
        }
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onSingleTap: () -> Void
        weak var scrollView: UIScrollView?
        weak var zoomView: UIView?

        init(onSingleTap: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            zoomView
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let zoomView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let targetScale: CGFloat = 2.4
                let point = gesture.location(in: zoomView)
                let size = CGSize(
                    width: scrollView.bounds.width / targetScale,
                    height: scrollView.bounds.height / targetScale
                )
                let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
                scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
            }
        }
    }
}
