@preconcurrency import AVFoundation
import CoreMedia
import Observation
@preconcurrency import Photos
import SwiftUI
import UIKit
import VeyoMobileCore

/// Entry source for the full-screen quick video preview & highlight trim workflow.
enum QuickVideoTrimSource: Identifiable {
    case photoLibrary(localIdentifier: String, filename: String?)
    case projectItem(MediaBinItem)

    var id: String {
        switch self {
        case .photoLibrary(let localID, _):
            return "photo_\(localID)"
        case .projectItem(let item):
            return "project_\(item.id.uuidString)"
        }
    }

    var fallbackFilename: String {
        switch self {
        case .photoLibrary(let localID, let filename):
            return filename ?? "VID_\(localID.prefix(8)).MP4"
        case .projectItem(let item):
            return item.filename
        }
    }
}

private struct QuickTrimAVAssetBox: @unchecked Sendable {
    let asset: AVAsset?
}

private struct QuickTrimImageBox: @unchecked Sendable {
    let image: UIImage?
}

@MainActor
@Observable
private final class QuickTrimPlayerController {
    var player: AVPlayer?
    var isLoading: Bool = true
    var loadError: String?
    var isPlaying: Bool = false
    var currentTime: Double = 0
    var duration: Double = 0
    var displayFilename: String = ""
    var originalFileBytes: Int64 = 0
    var resolvedVideoURL: URL?
    var filmstrip: [UIImage] = []

    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var filmstripTask: Task<Void, Never>?
    private var securityScopedURL: URL?
    private var isScrubbingInternally: Bool = false

    func load(source: QuickVideoTrimSource, viewModel: DarkroomViewModel) async {
        teardown()
        isLoading = true
        loadError = nil
        displayFilename = source.fallbackFilename

        switch source {
        case .photoLibrary(let localID, let providedName):
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
            guard let phAsset = fetch.firstObject else {
                loadError = "未在系统相册中找到该视频"
                isLoading = false
                return
            }
            let resources = PHAssetResource.assetResources(for: phAsset)
            let primary = resources.first(where: { $0.type == .video }) ?? resources.first
            if let origName = primary?.originalFilename, !origName.isEmpty {
                displayFilename = origName
            } else if let providedName, !providedName.isEmpty {
                displayFilename = providedName
            }
            originalFileBytes = (primary?.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0

            let assetBox = await requestPhotoAVAsset(for: phAsset)
            guard let avAsset = assetBox.asset else {
                loadError = "无法读取该视频（可能仍在 iCloud 下载中）"
                isLoading = false
                return
            }
            if let urlAsset = avAsset as? AVURLAsset {
                resolvedVideoURL = urlAsset.url
                if originalFileBytes <= 0 {
                    let attrs = try? FileManager.default.attributesOfItem(atPath: urlAsset.url.path)
                    originalFileBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                }
            }
            await attach(asset: avAsset, fallbackDuration: phAsset.duration)

        case .projectItem(let item):
            displayFilename = item.filename
            originalFileBytes = item.fileSizeBytes ?? 0
            guard let playableURL = await viewModel.resolvePlayableVideoURL(for: item) else {
                loadError = "无法读取该视频文件，请确认素材在线"
                isLoading = false
                return
            }
            if playableURL.startAccessingSecurityScopedResource() {
                securityScopedURL = playableURL
            }
            resolvedVideoURL = playableURL
            if originalFileBytes <= 0 {
                let attrs = try? FileManager.default.attributesOfItem(atPath: playableURL.path)
                originalFileBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            }
            let urlAsset = AVURLAsset(url: playableURL)
            await attach(asset: urlAsset, fallbackDuration: item.metadata?.durationSeconds ?? 0)
        }
    }

    private func requestPhotoAVAsset(for phAsset: PHAsset) async -> QuickTrimAVAssetBox {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options) { avAsset, _, _ in
                continuation.resume(returning: QuickTrimAVAssetBox(asset: avAsset))
            }
        }
    }

    private func attach(asset: AVAsset, fallbackDuration: Double) async {
        let loadedDur = (try? await asset.load(.duration).seconds) ?? fallbackDuration
        let safeDuration = (loadedDur.isFinite && loadedDur > 0) ? loadedDur : max(0, fallbackDuration)
        duration = safeDuration
        currentTime = 0

        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.actionAtItemEnd = .pause
        player = newPlayer

        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserverToken = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            let sec = cmTime.seconds
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbingInternally, sec.isFinite else { return }
                self.currentTime = min(max(0, sec), max(0, self.duration))
                self.isPlaying = (self.player?.rate ?? 0) > 0.01
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isPlaying = false
            }
        }

        isLoading = false
        generateFilmstrip(for: asset, totalDuration: safeDuration)
    }

    private func generateFilmstrip(for asset: AVAsset, totalDuration: Double) {
        filmstripTask?.cancel()
        filmstrip = []
        guard totalDuration > 0.1 else { return }

        let assetBox = QuickTrimAVAssetBox(asset: asset)
        let slotCount = 10

        filmstripTask = Task.detached(priority: .utility) { [weak self] in
            guard let sourceAsset = assetBox.asset else { return }
            let generator = AVAssetImageGenerator(asset: sourceAsset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 180, height: 120)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

            var images: [UIImage] = []
            images.reserveCapacity(slotCount)

            for idx in 0..<slotCount {
                if Task.isCancelled { return }
                let sample = totalDuration * (Double(idx) + 0.5) / Double(slotCount)
                let cm = CMTime(seconds: min(max(0, sample), max(0, totalDuration - 0.02)), preferredTimescale: 600)
                if let cg = try? await generator.image(at: cm).image {
                    images.append(UIImage(cgImage: cg))
                }
                if idx == 2 || idx == slotCount - 1 {
                    let snapshot = images
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        self.filmstrip = snapshot
                    }
                }
            }
        }
    }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0.2 && currentTime >= duration - 0.1 {
                seek(to: 0, accurate: true)
            }
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func step(by deltaSeconds: Double) {
        let target = min(max(0, currentTime + deltaSeconds), max(0, duration))
        seek(to: target, accurate: true)
    }

    func beginScrubbing() {
        isScrubbingInternally = true
        pause()
    }

    func seek(to seconds: Double, accurate: Bool) {
        let clamped = min(max(0, seconds), max(0, duration))
        currentTime = clamped
        guard let player else { return }
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        if accurate {
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            let tol = CMTime(seconds: 0.12, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: tol, toleranceAfter: tol)
        }
    }

    func endScrubbing(at seconds: Double) {
        seek(to: seconds, accurate: true)
        isScrubbingInternally = false
    }

    func teardown() {
        filmstripTask?.cancel()
        filmstripTask = nil
        if let token = timeObserverToken {
            player?.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player = nil
        isPlaying = false
        if let scoped = securityScopedURL {
            scoped.stopAccessingSecurityScopedResource()
            securityScopedURL = nil
        }
    }
}

private struct QuickTrimAVPlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// Full-screen quick video preview & highlight trim sheet.
/// Lets users expand a video, mark one or more highlight moments, losslessly "Save as New Clip"
/// with ±15s safety buffers, and delete the bloated original only after explicit post-save consent.
struct QuickVideoHighlightTrimSheet: View {
    let source: QuickVideoTrimSource
    @Bindable var viewModel: DarkroomViewModel
    let onCompleted: (_ didMutateLibrary: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var controller = QuickTrimPlayerController()
    @State private var highlights: [VideoHighlightSegment] = []
    @State private var selectedHighlightID: UUID?
    @State private var pendingInPoint: Double?

    @State private var isSaving: Bool = false
    @State private var saveProgressText: String = ""
    @State private var errorMessage: String?
    @State private var savedSummary: SavedHighlightClipsSummary?
    @State private var isShowingDeleteOriginalAlert: Bool = false
    @State private var isDeletingOriginal: Bool = false
    @State private var didSaveNewClips: Bool = false

    private let handleSeconds: Double = VideoHighlightPlanner.defaultHandleSeconds

    private var mergedRanges: [VideoHighlightMergedRange] {
        VideoHighlightPlanner.planSlimmedSegments(
            highlights: highlights,
            assetDuration: controller.duration,
            handleSeconds: handleSeconds
        )
    }

    private var totalRetainedSeconds: Double {
        mergedRanges.reduce(0.0) { $0 + $1.paddedDurationSeconds }
    }

    private var estimatedSavingsPercent: Int {
        let ratio = VideoHighlightPlanner.estimatedSpaceSavingsRatio(
            mergedRanges: mergedRanges,
            assetDuration: controller.duration
        )
        return Int((ratio * 100).rounded())
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 8)

                videoStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                quickTrimDock
            }

            if isSaving || isDeletingOriginal {
                busyOverlay
            }
        }
        .preferredColorScheme(.dark)
        .task(id: source.id) {
            if case .projectItem(let item) = source {
                highlights = viewModel.videoHighlights(for: item.id)
                selectedHighlightID = highlights.first?.id
            }
            await controller.load(source: source, viewModel: viewModel)
        }
        .onDisappear {
            controller.teardown()
        }
        .alert(
            savedAlertTitle,
            isPresented: $isShowingDeleteOriginalAlert
        ) {
            Button("同意并删除原视频", role: .destructive) {
                Task { await deleteOriginalVideoAfterConsent() }
            }
            Button("保留原视频", role: .cancel) {
                finishAndDismiss(didMutate: true)
            }
        } message: {
            Text(savedAlertMessage)
        }
        .alert(
            "操作提示",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("知道了", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Top Navigation Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                controller.pause()
                finishAndDismiss(didMutate: didSaveNewClips)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(controller.displayFilename)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    if controller.duration > 0 {
                        Text("总长 \(formatTime(controller.duration))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    if controller.originalFileBytes > 0 {
                        Text("· \(ByteCountFormatter.string(fromByteCount: controller.originalFileBytes, countStyle: .file))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                    }
                }
            }

            Spacer()

            if !highlights.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    highlights.removeAll()
                    selectedHighlightID = nil
                    pendingInPoint = nil
                } label: {
                    Text("清空高光")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.destructive)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.destructive.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Full-Screen Video Preview Stage

    private var videoStage: some View {
        ZStack {
            if controller.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("正在加载视频…")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            } else if let err = controller.loadError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(VeyoTheme.warningAmber)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            } else if let player = controller.player {
                QuickTrimAVPlayerView(player: player)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        controller.togglePlayPause()
                    }
                    .overlay {
                        if !controller.isPlaying {
                            Image(systemName: "play.fill")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 60, height: 60)
                                .background(Color.black.opacity(0.55), in: Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
    }

    // MARK: - Bottom Quick-Trim & Highlight Dock

    private var quickTrimDock: some View {
        VStack(spacing: 10) {
            // Transport + timecode row
            HStack(spacing: 14) {
                Button {
                    controller.step(by: -5)
                } label: {
                    Image(systemName: "gobackward.5")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(width: 38, height: 38)
                        .background(VeyoTheme.accent, in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    controller.step(by: 5)
                } label: {
                    Image(systemName: "goforward.5")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer()

                HStack(spacing: 4) {
                    Text(formatTimePrecise(controller.currentTime))
                        .foregroundStyle(.white)
                    Text("/")
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text(formatTimePrecise(controller.duration))
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .font(.caption.monospacedDigit().weight(.semibold))
            }

            // Filmstrip timeline with ±15s safety buffer preview + draggable highlight handles
            QuickHighlightTimelineView(
                duration: controller.duration,
                currentTime: controller.currentTime,
                filmstrip: controller.filmstrip,
                highlights: highlights,
                mergedRanges: mergedRanges,
                selectedHighlightID: selectedHighlightID,
                pendingInPoint: pendingInPoint,
                onBeginScrub: { controller.beginScrubbing() },
                onScrub: { sec in controller.seek(to: sec, accurate: false) },
                onEndScrub: { sec in controller.endScrubbing(at: sec) },
                onSelectHighlight: { id in
                    selectedHighlightID = id
                    if let seg = highlights.first(where: { $0.id == id }) {
                        controller.pause()
                        controller.seek(to: seg.startSeconds, accurate: true)
                    }
                },
                onUpdateHighlight: { id, newStart, newEnd, previewTime in
                    updateHighlight(id: id, start: newStart, end: newEnd)
                    controller.seek(to: previewTime, accurate: false)
                },
                onCommitHighlight: { previewTime in
                    controller.seek(to: previewTime, accurate: true)
                }
            )
            .frame(height: 62)

            // Quick-mark action buttons
            HStack(spacing: 8) {
                Button {
                    markInPoint()
                } label: {
                    Label(
                        pendingInPoint == nil ? "设入点" : "入点 \(formatTime(pendingInPoint!))",
                        systemImage: "arrow.right.to.line"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(pendingInPoint != nil ? VeyoTheme.onAccent : .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        pendingInPoint != nil ? VeyoTheme.warningAmber : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    markOutPoint()
                } label: {
                    Label("设出点", systemImage: "arrow.left.to.line")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    quickMarkHighlightAroundPlayhead()
                } label: {
                    Label("一键高光 ±5s", systemImage: "bolt.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .disabled(controller.duration <= 0.3 || isSaving)

            // Marked highlight chips
            if !highlights.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(highlights.enumerated()), id: \.element.id) { index, seg in
                            let isSelected = seg.id == selectedHighlightID
                            HStack(spacing: 5) {
                                Button {
                                    selectedHighlightID = seg.id
                                    controller.pause()
                                    controller.seek(to: seg.startSeconds, accurate: true)
                                } label: {
                                    Text("高光\(index + 1) \(formatTime(seg.startSeconds))–\(formatTime(seg.endSeconds))")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : .white)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    removeHighlight(id: seg.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isSelected ? VeyoTheme.onAccent.opacity(0.85) : VeyoTheme.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? VeyoTheme.accent : Color.white.opacity(0.12),
                                in: Capsule()
                            )
                        }
                    }
                }
            }

            // Live ±15s safety buffer & space-saving summary
            HStack(spacing: 6) {
                Image(systemName: "scissors")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VeyoTheme.accent)
                if highlights.isEmpty {
                    Text("拖动进度条后点「一键高光 ±5s」或「设入/出点」，将自动保留前后各 15 秒缓冲")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(2)
                } else {
                    Text("已标 \(highlights.count) 段高光 · 含前后 15s 共保留 \(formatTime(totalRetainedSeconds))（存为 \(mergedRanges.count) 个新片段 · 约省 \(estimatedSavingsPercent)% 空间）")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }

            // Primary Save-as-New-Clip CTA
            Button {
                Task { await saveHighlightsAsNewClips() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down.on.square.fill")
                    Text("保留高光存为新片段（±15s）")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(VeyoTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    (highlights.isEmpty || controller.duration <= 0.3 || isSaving)
                        ? VeyoTheme.accent.opacity(0.32)
                        : VeyoTheme.accent,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(highlights.isEmpty || controller.duration <= 0.3 || isSaving)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(
            VeyoTheme.surface.opacity(0.96)
                .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VeyoTheme.border)
                .frame(height: 1)
        }
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .tint(VeyoTheme.accent)
                    .scaleEffect(1.15)
                Text(isDeletingOriginal ? "正在清理原视频…" : (saveProgressText.isEmpty ? "正在无损存为新片段…" : saveProgressText))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("零转码无损直切，保留原画质与前后 15 秒缓冲")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            .padding(22)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
        }
    }

    // MARK: - Highlight Editing Actions

    private func markInPoint() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        pendingInPoint = controller.currentTime
    }

    private func markOutPoint() {
        guard controller.duration > 0.3 else { return }
        let outSec = controller.currentTime
        let inSec = pendingInPoint ?? max(0, outSec - 5.0)
        pendingInPoint = nil
        addHighlight(start: inSec, end: outSec)
    }

    private func quickMarkHighlightAroundPlayhead() {
        guard controller.duration > 0.3 else { return }
        let center = controller.currentTime
        let start = max(0, center - 5.0)
        let end = min(controller.duration, max(start + VideoHighlightPlanner.minimumHighlightDuration, center + 5.0))
        pendingInPoint = nil
        addHighlight(start: start, end: end)
    }

    private func addHighlight(start: Double, end: Double) {
        let s = max(0, min(start, end))
        let e = min(controller.duration, max(start, end))
        guard (e - s) >= VideoHighlightPlanner.minimumHighlightDuration else {
            errorMessage = "高光片段时长需大于 0.3 秒"
            return
        }
        let seg = VideoHighlightSegment(startSeconds: s, endSeconds: e)
        highlights.append(seg)
        highlights.sort { $0.startSeconds < $1.startSeconds }
        selectedHighlightID = seg.id
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func updateHighlight(id: UUID, start: Double, end: Double) {
        guard let idx = highlights.firstIndex(where: { $0.id == id }) else { return }
        let safeMax = max(VideoHighlightPlanner.minimumHighlightDuration, controller.duration)
        let minDur = min(VideoHighlightPlanner.minimumHighlightDuration, safeMax)
        let clampedStart = min(max(0, start), max(0, safeMax - minDur))
        let clampedEnd = min(max(clampedStart + minDur, end), safeMax)
        let existing = highlights[idx]
        highlights[idx] = VideoHighlightSegment(
            id: existing.id,
            startSeconds: clampedStart,
            endSeconds: clampedEnd,
            label: existing.label
        )
        highlights.sort { $0.startSeconds < $1.startSeconds }
    }

    private func removeHighlight(id: UUID) {
        highlights.removeAll { $0.id == id }
        if selectedHighlightID == id {
            selectedHighlightID = highlights.first?.id
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Step 1: Lossless "Save as New Clip" (±15s)

    private func saveHighlightsAsNewClips() async {
        guard !highlights.isEmpty, !isSaving else { return }
        controller.pause()
        isSaving = true
        saveProgressText = "正在无损存为新片段…"
        defer { isSaving = false }

        do {
            let summary: SavedHighlightClipsSummary
            switch source {
            case .photoLibrary(let localID, _):
                summary = try await savePhotoLibraryHighlightsAsNewClips(localIdentifier: localID)
            case .projectItem(let item):
                summary = try await viewModel.saveProjectVideoHighlightsAsNewClips(
                    clipID: item.id,
                    highlights: highlights,
                    handleSeconds: handleSeconds,
                    alsoSaveToPhotosLibrary: item.photoLocalIdentifier != nil
                ) { text in
                    saveProgressText = text
                }
            }
            savedSummary = summary
            didSaveNewClips = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            isShowingDeleteOriginalAlert = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func savePhotoLibraryHighlightsAsNewClips(localIdentifier: String) async throws -> SavedHighlightClipsSummary {
        guard let sourceURL = controller.resolvedVideoURL else {
            throw VideoHighlightSlimmerError.exportFailed("无法获取相册视频源文件")
        }
        let planned = VideoHighlightPlanner.planSlimmedSegments(
            highlights: highlights,
            assetDuration: controller.duration,
            handleSeconds: handleSeconds
        )
        guard !planned.isEmpty else {
            throw VideoHighlightSlimmerError.noHighlightsPlanned
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoQuickTrim_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let extracted = try await VideoHighlightSlimmer.extractSlimmedFiles(
            sourceURL: sourceURL,
            projectID: UUID(),
            baseFilename: controller.displayFilename,
            mergedRanges: planned,
            destinationDirectory: tempDir
        ) { current, total in
            Task { @MainActor in
                saveProgressText = "正在无损提取高光 (\(current)/\(total))…"
            }
        }

        let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
        for (idx, fileResult) in extracted.enumerated() {
            saveProgressText = "正在保存到系统相册 (\(idx + 1)/\(extracted.count))…"
            try await VideoHighlightSlimmer.saveVideoToPhotosLibrary(
                fileURL: fileResult.outputURL,
                creationDate: phAsset?.creationDate,
                location: phAsset?.location
            )
        }

        let totalBytes = extracted.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        let retainedDuration = extracted.reduce(0.0) { $0 + $1.actualDurationSeconds }
        return SavedHighlightClipsSummary(
            clipCount: extracted.count,
            totalOutputBytes: totalBytes,
            originalFileBytes: controller.originalFileBytes,
            savedToPhotosCount: extracted.count,
            retainedDurationSeconds: retainedDuration,
            originalDurationSeconds: controller.duration,
            handleSeconds: handleSeconds
        )
    }

    // MARK: - Step 2: User-Consented Original Deletion

    private func deleteOriginalVideoAfterConsent() async {
        isDeletingOriginal = true
        defer { isDeletingOriginal = false }

        switch source {
        case .photoLibrary(let localID, _):
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
                    if assets.count > 0 {
                        PHAssetChangeRequest.deleteAssets(assets)
                    }
                }
                if let summary = savedSummary {
                    let freedText = summary.estimatedFreedBytes > 0
                        ? "约释放 \(ByteCountFormatter.string(fromByteCount: summary.estimatedFreedBytes, countStyle: .file))"
                        : "约省 \(summary.estimatedSavingsPercent)% 空间"
                    viewModel.postToast("已保存 \(summary.clipCount) 个高光新片段并删除原视频（\(freedText)）")
                }
                finishAndDismiss(didMutate: true)
            } catch {
                // User cancelled iOS Photos delete prompt or system rejected deletion; new clips are safely saved.
                viewModel.postToast("已保留原视频，高光新片段已保存至系统相册")
                finishAndDismiss(didMutate: true)
            }

        case .projectItem(let item):
            await viewModel.removeItemsFromProject(ids: [item.id], deleteOriginalFiles: true)
            if let summary = savedSummary {
                let freedText = summary.estimatedFreedBytes > 0
                    ? "约释放 \(ByteCountFormatter.string(fromByteCount: summary.estimatedFreedBytes, countStyle: .file))"
                    : "约省 \(summary.estimatedSavingsPercent)% 空间"
                viewModel.postToast("已存为 \(summary.clipCount) 个新片段并清理原视频（\(freedText)）")
            }
            finishAndDismiss(didMutate: true)
        }
    }

    private func finishAndDismiss(didMutate: Bool) {
        onCompleted(didMutate)
        dismiss()
    }

    // MARK: - Alert Copy & Formatting

    private var savedAlertTitle: String {
        guard let summary = savedSummary else { return "已保存新片段" }
        return "已无损保存 \(summary.clipCount) 个新片段"
    }

    private var savedAlertMessage: String {
        guard let summary = savedSummary else { return "" }
        let newSize = ByteCountFormatter.string(fromByteCount: summary.totalOutputBytes, countStyle: .file)
        let origSize = summary.originalFileBytes > 0
            ? ByteCountFormatter.string(fromByteCount: summary.originalFileBytes, countStyle: .file)
            : nil
        let freedSize = summary.estimatedFreedBytes > 0
            ? ByteCountFormatter.string(fromByteCount: summary.estimatedFreedBytes, countStyle: .file)
            : nil

        var lines: [String] = []
        let destText = summary.savedToPhotosCount > 0 ? "已按原画质存为新片段（含前后 \(Int(summary.handleSeconds)) 秒缓冲，共 \(newSize)）。" : "已在项目内无损存为新片段（含前后 \(Int(summary.handleSeconds)) 秒缓冲，共 \(newSize)）。"
        lines.append(destText)
        if let origSize, let freedSize {
            lines.append("原视频约 \(origSize)，现在删除原视频预计可释放 \(freedSize)（约 \(summary.estimatedSavingsPercent)%）储存空间。")
        } else {
            lines.append("现在删除原视频预计可节省约 \(summary.estimatedSavingsPercent)% 储存空间。")
        }
        lines.append("是否同意删除原视频？（系统相册原片将移至「最近删除」保留 30 天）")
        return lines.joined(separator: "\n")
    }

    private func formatTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let total = Int(clamped.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    private func formatTimePrecise(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let m = Int(clamped) / 60
        let s = clamped - Double(m * 60)
        return String(format: "%02d:%04.1f", m, s)
    }
}

// MARK: - Interactive Filmstrip Timeline with ±15s Buffer & Draggable Highlight Handles

private struct QuickHighlightTimelineView: View {
    let duration: Double
    let currentTime: Double
    let filmstrip: [UIImage]
    let highlights: [VideoHighlightSegment]
    let mergedRanges: [VideoHighlightMergedRange]
    let selectedHighlightID: UUID?
    let pendingInPoint: Double?
    let onBeginScrub: () -> Void
    let onScrub: (Double) -> Void
    let onEndScrub: (Double) -> Void
    let onSelectHighlight: (UUID) -> Void
    let onUpdateHighlight: (UUID, Double, Double, Double) -> Void
    let onCommitHighlight: (Double) -> Void

    @State private var isScrubbing: Bool = false
    @State private var dragStartSegment: VideoHighlightSegment?

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = max(1, geo.size.height)
            let safeDur = max(0.01, duration)

            ZStack(alignment: .leading) {
                // 1. Filmstrip background
                HStack(spacing: 0) {
                    if filmstrip.isEmpty {
                        Color.white.opacity(0.08)
                    } else {
                        ForEach(Array(filmstrip.enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: width / CGFloat(filmstrip.count), height: height - 8)
                                .clipped()
                        }
                    }
                }
                .frame(width: width, height: height - 8)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )

                // 2. ±15s safety buffer windows (translucent dashed overlay)
                ForEach(mergedRanges) { range in
                    let x0 = CGFloat(range.paddedStart / safeDur) * width
                    let x1 = CGFloat(range.paddedEnd / safeDur) * width
                    let w = max(6, x1 - x0)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(VeyoTheme.accent.opacity(0.22))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    VeyoTheme.accent.opacity(0.85),
                                    style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                                )
                        )
                        .frame(width: w, height: height - 8)
                        .offset(x: x0)
                        .allowsHitTesting(false)
                }

                // 3. Highlight core blocks (tap to select + draggable left/right trim handles)
                ForEach(highlights) { seg in
                    let x0 = CGFloat(seg.startSeconds / safeDur) * width
                    let x1 = CGFloat(seg.endSeconds / safeDur) * width
                    let blockW = max(14, x1 - x0)
                    let isSelected = seg.id == selectedHighlightID

                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isSelected ? VeyoTheme.accent.opacity(0.55) : VeyoTheme.ratingStar.opacity(0.42))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(isSelected ? Color.white : VeyoTheme.ratingStar, lineWidth: isSelected ? 2 : 1.2)
                            )
                            .onTapGesture {
                                onSelectHighlight(seg.id)
                            }

                        if isSelected {
                            HStack {
                                trimHandleCapsule
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                if dragStartSegment == nil {
                                                    dragStartSegment = seg
                                                }
                                                guard let base = dragStartSegment else { return }
                                                let deltaSec = Double(value.translation.width / width) * safeDur
                                                let nextStart = min(max(0, base.startSeconds + deltaSec), base.endSeconds - VideoHighlightPlanner.minimumHighlightDuration)
                                                onUpdateHighlight(seg.id, nextStart, base.endSeconds, nextStart)
                                            }
                                            .onEnded { _ in
                                                if let current = highlights.first(where: { $0.id == seg.id }) {
                                                    onCommitHighlight(current.startSeconds)
                                                }
                                                dragStartSegment = nil
                                            }
                                    )
                                Spacer(minLength: 0)
                                trimHandleCapsule
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                if dragStartSegment == nil {
                                                    dragStartSegment = seg
                                                }
                                                guard let base = dragStartSegment else { return }
                                                let deltaSec = Double(value.translation.width / width) * safeDur
                                                let nextEnd = max(base.startSeconds + VideoHighlightPlanner.minimumHighlightDuration, min(safeDur, base.endSeconds + deltaSec))
                                                onUpdateHighlight(seg.id, base.startSeconds, nextEnd, nextEnd)
                                            }
                                            .onEnded { _ in
                                                if let current = highlights.first(where: { $0.id == seg.id }) {
                                                    onCommitHighlight(current.endSeconds)
                                                }
                                                dragStartSegment = nil
                                            }
                                    )
                            }
                        }
                    }
                    .frame(width: blockW, height: height - 8)
                    .offset(x: x0)
                }

                // 4. Pending In-point marker
                if let inSec = pendingInPoint {
                    let xIn = CGFloat(min(max(0, inSec / safeDur), 1)) * width
                    Rectangle()
                        .fill(VeyoTheme.warningAmber)
                        .frame(width: 2.5, height: height - 4)
                        .offset(x: max(0, min(width - 2.5, xIn - 1.25)))
                        .allowsHitTesting(false)
                }

                // 5. Playhead needle
                let playX = CGFloat(min(max(0, currentTime / safeDur), 1)) * width
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .frame(width: 3, height: height)
                    .shadow(color: .black.opacity(0.7), radius: 2)
                    .offset(x: max(0, min(width - 3, playX - 1.5)))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        if !isScrubbing {
                            isScrubbing = true
                            onBeginScrub()
                        }
                        let frac = min(max(0, value.location.x / width), 1)
                        onScrub(Double(frac) * duration)
                    }
                    .onEnded { value in
                        guard duration > 0 else { return }
                        let frac = min(max(0, value.location.x / width), 1)
                        isScrubbing = false
                        onEndScrub(Double(frac) * duration)
                    }
            )
        }
    }

    private var trimHandleCapsule: some View {
        Capsule()
            .fill(Color.white)
            .frame(width: 8, height: 28)
            .padding(.horizontal, 2)
            .shadow(color: .black.opacity(0.55), radius: 2)
            .contentShape(Rectangle().inset(by: -10))
    }
}
