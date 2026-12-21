import AVFoundation
import SwiftUI
import UIKit

/// Full-bleed cinematic cold-launch video splash screen for VEYO Mobile.
/// Plays the bundled `VeyoLaunchVideo` data asset from Assets.xcassets with zero-lag caching,
/// ambient audio mixing, tap-to-skip, and a graceful safety timeout.
struct LaunchSplashView: View {
    let onFinished: () -> Void

    @State private var videoURL: URL?
    @State private var isDismissing = false
    @State private var hasCompleted = false

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            if let videoURL {
                LaunchVideoPlayerRepresentable(
                    url: videoURL,
                    onPlaybackEnded: {
                        triggerDismiss()
                    }
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            triggerDismiss()
        }
        .scaleEffect(isDismissing ? 1.03 : 1.0)
        .opacity(isDismissing ? 0.0 : 1.0)
        .allowsHitTesting(!isDismissing)
        .task {
            await prepareAndRunSafetyTimer()
        }
    }

    @MainActor
    private func prepareAndRunSafetyTimer() async {
        // Respect hardware silent switch and never interrupt background music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])

        if let url = Self.resolveCachedVideoURL() {
            videoURL = url
            // Safety ceiling in case playback notification never fires (video is ~4.0s).
            try? await Task.sleep(for: .milliseconds(4600))
            triggerDismiss()
        } else {
            // Fallback if asset is unavailable so cold launch never stalls.
            try? await Task.sleep(for: .milliseconds(250))
            triggerDismiss()
        }
    }

    @MainActor
    private func triggerDismiss() {
        guard !hasCompleted else { return }
        hasCompleted = true

        withAnimation(.easeOut(duration: 0.32)) {
            isDismissing = true
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            onFinished()
        }
    }

    private static func resolveCachedVideoURL() -> URL? {
        guard let dataAsset = NSDataAsset(name: "VeyoLaunchVideo") else {
            return nil
        }
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fileURL = cachesDir.appendingPathComponent("VeyoLaunchVideo_v1.mp4")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let existingSize = attrs[.size] as? Int,
           existingSize == dataAsset.data.count {
            return fileURL
        }

        do {
            try dataAsset.data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }
}

// MARK: - Zero-Lag Full-Bleed AVPlayerLayer Host

private struct LaunchVideoPlayerRepresentable: UIViewRepresentable {
    let url: URL
    let onPlaybackEnded: @MainActor @Sendable () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPlaybackEnded: onPlaybackEnded)
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false

        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.backgroundColor = UIColor.black.cgColor

        context.coordinator.attach(player: player, item: item)
        player.play()
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        // Static one-shot splash playback; no dynamic updates required.
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.detach()
        uiView.playerLayer.player?.pause()
        uiView.playerLayer.player = nil
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            // Safe because layerClass is AVPlayerLayer.self.
            layer as! AVPlayerLayer
        }
    }

    @MainActor
    final class Coordinator {
        private let onPlaybackEnded: @MainActor @Sendable () -> Void
        private var endObserver: NSObjectProtocol?
        private var player: AVPlayer?

        init(onPlaybackEnded: @MainActor @Sendable @escaping () -> Void) {
            self.onPlaybackEnded = onPlaybackEnded
        }

        func attach(player: AVPlayer, item: AVPlayerItem) {
            detach()
            self.player = player
            let callback = onPlaybackEnded
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    callback()
                }
            }
        }

        func detach() {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            player?.pause()
            player = nil
        }
    }
}
