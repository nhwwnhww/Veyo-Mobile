import AVFoundation
import Foundation
import Observation
import VeyoMobileCore

/// Lightweight MainActor audio player controller synchronizing Workspace BGM playback with the timeline playhead,
/// plus standalone audition preview inside the Music Picker sheet.
@MainActor
@Observable
public final class WorkspaceAudioPlaybackController {
    private var timelinePlayer: AVAudioPlayer?
    private var loadedRelativePath: String?

    private var previewPlayer: AVAudioPlayer?
    public private(set) var previewingTrackID: String?

    public init() {}

    /// Synchronizes BGM playback state, seek position, and fade envelope with the Workspace timeline playhead.
    public func sync(
        timeline: WorkspaceTimelineSequence,
        playheadSeconds: Double,
        isPlaying: Bool
    ) {
        guard isPlaying else {
            if timelinePlayer?.isPlaying == true {
                timelinePlayer?.pause()
            }
            return
        }

        // Stop any sheet audition preview when main timeline plays
        stopPreview()

        guard let hit = timeline.activeAudio(at: playheadSeconds) else {
            if timelinePlayer?.isPlaying == true {
                timelinePlayer?.pause()
            }
            return
        }

        if loadedRelativePath != hit.clip.localRelativePath || timelinePlayer == nil {
            loadTimelinePlayer(relativePath: hit.clip.localRelativePath)
        }

        guard let player = timelinePlayer else { return }

        let targetTime = min(max(0, hit.sourceTimeSeconds), max(0, player.duration - 0.05))
        if abs(player.currentTime - targetTime) > 0.18 || !player.isPlaying {
            player.currentTime = targetTime
        }
        player.volume = Float(hit.effectiveVolume)
        if !player.isPlaying {
            configureAudioSessionIfNeeded()
            player.play()
        }
    }

    public func pauseTimelineAudio() {
        timelinePlayer?.pause()
    }

    public func stopTimelineAudio() {
        timelinePlayer?.stop()
        timelinePlayer = nil
        loadedRelativePath = nil
    }

    /// Toggles audition preview playback for a track inside the Music Picker sheet.
    public func togglePreview(url: URL, trackID: String) {
        if previewingTrackID == trackID, previewPlayer?.isPlaying == true {
            stopPreview()
            return
        }
        stopPreview()
        pauseTimelineAudio()
        configureAudioSessionIfNeeded()
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            player.play()
            previewPlayer = player
            previewingTrackID = trackID
        } catch {
            previewPlayer = nil
            previewingTrackID = nil
        }
    }

    public func stopPreview() {
        previewPlayer?.stop()
        previewPlayer = nil
        previewingTrackID = nil
    }

    private func loadTimelinePlayer(relativePath: String) {
        timelinePlayer?.stop()
        timelinePlayer = nil
        loadedRelativePath = nil

        let url = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        configureAudioSessionIfNeeded()
        if let player = try? AVAudioPlayer(contentsOf: url) {
            player.prepareToPlay()
            timelinePlayer = player
            loadedRelativePath = relativePath
        }
    }

    private func configureAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }
}
