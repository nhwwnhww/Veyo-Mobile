import Foundation

/// Reserved media type discriminator supporting video now and photo in Phase 2.
public enum MediaAssetType: String, Codable, Equatable, Hashable, Sendable {
    case video
    case photo
}

/// Zero-copy reference pointing to the user's original file or Photos asset.
/// Veyo Mobile never copies original media files into the App sandbox.
public enum MediaSourceReference: Codable, Equatable, Hashable, Sendable {
    case fileBookmark(
        bookmarkData: Data?,
        originalPath: String,
        filename: String,
        relativePath: String?,
        fileSizeBytes: Int64?,
        folderBookmarkKey: String?
    )
    case photoLibrary(
        localIdentifier: String,
        filename: String
    )

    public var filename: String {
        switch self {
        case .fileBookmark(_, _, let filename, _, _, _): filename
        case .photoLibrary(_, let filename): filename
        }
    }

    public var isPhotoLibrary: Bool {
        if case .photoLibrary = self { return true }
        return false
    }
}

/// Lightweight per-clip index entry stored inside a `.veyoproj.json` project file.
public struct ProjectMediaEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var assetType: MediaAssetType
    public var source: MediaSourceReference
    public var captureDate: Date
    public var importedDate: Date
    public var rating: Int
    public var grade: MobileGradeConfiguration
    public var photoGrade: PhotoGradeSettings?
    public var editedAt: Date?
    public var ratingUpdatedAt: Date?
    public var gradeUpdatedAt: Date?
    public var lastModifiedByDeviceID: String?
    public var lastPlayheadSeconds: Double
    public var cachedDurationSeconds: Double?
    public var cachedSpecBadge: String?

    public init(
        id: UUID = UUID(),
        assetType: MediaAssetType = .video,
        source: MediaSourceReference,
        captureDate: Date = Date(),
        importedDate: Date = Date(),
        rating: Int = 0,
        grade: MobileGradeConfiguration = .default,
        photoGrade: PhotoGradeSettings? = nil,
        editedAt: Date? = nil,
        ratingUpdatedAt: Date? = nil,
        gradeUpdatedAt: Date? = nil,
        lastModifiedByDeviceID: String? = nil,
        lastPlayheadSeconds: Double = 0,
        cachedDurationSeconds: Double? = nil,
        cachedSpecBadge: String? = nil
    ) {
        self.id = id
        self.assetType = assetType
        self.source = source
        self.captureDate = captureDate
        self.importedDate = importedDate
        self.rating = min(max(rating, 0), 5)
        self.grade = grade
        self.photoGrade = photoGrade
        self.editedAt = editedAt
        self.ratingUpdatedAt = ratingUpdatedAt
        self.gradeUpdatedAt = gradeUpdatedAt
        self.lastModifiedByDeviceID = lastModifiedByDeviceID
        self.lastPlayheadSeconds = max(0, lastPlayheadSeconds)
        self.cachedDurationSeconds = cachedDurationSeconds
        self.cachedSpecBadge = cachedSpecBadge
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case assetType
        case source
        case captureDate
        case importedDate
        case rating
        case grade
        case photoGrade
        case editedAt
        case ratingUpdatedAt
        case gradeUpdatedAt
        case lastModifiedByDeviceID
        case lastPlayheadSeconds
        case cachedDurationSeconds
        case cachedSpecBadge
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.assetType = try container.decodeIfPresent(MediaAssetType.self, forKey: .assetType) ?? .video
        self.source = try container.decode(MediaSourceReference.self, forKey: .source)
        self.captureDate = try container.decodeIfPresent(Date.self, forKey: .captureDate) ?? Date()
        self.importedDate = try container.decodeIfPresent(Date.self, forKey: .importedDate) ?? Date()
        let rawRating = try container.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.rating = min(max(rawRating, 0), 5)
        self.grade = try container.decodeIfPresent(MobileGradeConfiguration.self, forKey: .grade) ?? .default
        self.photoGrade = try container.decodeIfPresent(PhotoGradeSettings.self, forKey: .photoGrade)
        self.editedAt = try container.decodeIfPresent(Date.self, forKey: .editedAt)
        self.ratingUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .ratingUpdatedAt)
        self.gradeUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .gradeUpdatedAt)
        self.lastModifiedByDeviceID = try container.decodeIfPresent(String.self, forKey: .lastModifiedByDeviceID)
        let playhead = try container.decodeIfPresent(Double.self, forKey: .lastPlayheadSeconds) ?? 0
        self.lastPlayheadSeconds = max(0, playhead)
        self.cachedDurationSeconds = try container.decodeIfPresent(Double.self, forKey: .cachedDurationSeconds)
        self.cachedSpecBadge = try container.decodeIfPresent(String.self, forKey: .cachedSpecBadge)
    }

    public var isEdited: Bool {
        assetType == .photo ? (photoGrade?.isEdited ?? false) : grade.isEdited
    }
}

/// Transition style placed at the cut boundary between two adjacent Workspace timeline clips.
public enum WorkspaceTransitionStyle: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case none
    case crossDissolve
    case dipToBlack

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "无转场"
        case .crossDissolve: "叠化"
        case .dipToBlack: "黑场"
        }
    }

    public var systemImage: String {
        switch self {
        case .none: "circle.fill"
        case .crossDissolve: "square.on.square.intersection.dashed"
        case .dipToBlack: "circle.lefthalf.filled"
        }
    }
}

/// A single non-destructive clip instance placed on the project's Workspace multi-clip timeline.
public struct WorkspaceTimelineClip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var mediaItemID: UUID
    public var sourceStartSeconds: Double
    public var sourceEndSeconds: Double
    public var speed: Double
    public var volume: Double
    public var transitionToNext: WorkspaceTransitionStyle
    public var transitionDurationSeconds: Double
    /// Rich, macOS-parity outgoing transition configuration (supports built-in & future cloud effects).
    public var outgoingTransition: WorkspaceTransitionConfig?

    public init(
        id: UUID = UUID(),
        mediaItemID: UUID,
        sourceStartSeconds: Double = 0,
        sourceEndSeconds: Double = 3.0,
        speed: Double = 1.0,
        volume: Double = 1.0,
        transitionToNext: WorkspaceTransitionStyle = .none,
        transitionDurationSeconds: Double = 0.4,
        outgoingTransition: WorkspaceTransitionConfig? = nil
    ) {
        self.id = id
        self.mediaItemID = mediaItemID
        self.sourceStartSeconds = max(0, sourceStartSeconds)
        self.sourceEndSeconds = max(self.sourceStartSeconds + 0.1, sourceEndSeconds)
        self.speed = min(max(speed, 0.25), 4.0)
        self.volume = min(max(volume, 0.0), 1.0)
        self.transitionToNext = transitionToNext
        self.transitionDurationSeconds = min(max(transitionDurationSeconds, 0.1), 2.0)
        self.outgoingTransition = outgoingTransition
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case mediaItemID
        case sourceStartSeconds
        case sourceEndSeconds
        case speed
        case volume
        case transitionToNext
        case transitionDurationSeconds
        case outgoingTransition
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.mediaItemID = try container.decode(UUID.self, forKey: .mediaItemID)
        let start = max(0, try container.decodeIfPresent(Double.self, forKey: .sourceStartSeconds) ?? 0)
        let end = try container.decodeIfPresent(Double.self, forKey: .sourceEndSeconds) ?? (start + 3.0)
        self.sourceStartSeconds = start
        self.sourceEndSeconds = max(start + 0.1, end)
        let rawSpeed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 1.0
        self.speed = min(max(rawSpeed, 0.25), 4.0)
        let rawVolume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1.0
        self.volume = min(max(rawVolume, 0.0), 1.0)
        self.transitionToNext = try container.decodeIfPresent(WorkspaceTransitionStyle.self, forKey: .transitionToNext) ?? .none
        let rawDur = try container.decodeIfPresent(Double.self, forKey: .transitionDurationSeconds) ?? 0.4
        self.transitionDurationSeconds = min(max(rawDur, 0.1), 2.0)
        self.outgoingTransition = try container.decodeIfPresent(WorkspaceTransitionConfig.self, forKey: .outgoingTransition)
    }

    /// Unified active transition config, seamlessly bridging legacy `transitionToNext` values.
    public var resolvedTransition: WorkspaceTransitionConfig? {
        if let outgoingTransition {
            return outgoingTransition
        }
        switch transitionToNext {
        case .none:
            return nil
        case .crossDissolve:
            return WorkspaceTransitionConfig(
                effectID: "cross_dissolve",
                name: "叠化",
                durationSeconds: transitionDurationSeconds
            )
        case .dipToBlack:
            return WorkspaceTransitionConfig(
                effectID: "dip_to_black",
                name: "黑场",
                durationSeconds: transitionDurationSeconds
            )
        }
    }

    public mutating func setTransition(_ config: WorkspaceTransitionConfig?) {
        self.outgoingTransition = config
        if let config {
            self.transitionToNext = config.legacyStyle
            self.transitionDurationSeconds = config.durationSeconds
        } else {
            self.transitionToNext = .none
        }
    }

    public var sourceDurationSeconds: Double {
        max(0.1, sourceEndSeconds - sourceStartSeconds)
    }

    public var timelineDurationSeconds: Double {
        max(0.1, sourceDurationSeconds / max(0.25, speed))
    }
}

/// A single non-destructive text / subtitle overlay placed on the Workspace T1 text track.
public struct WorkspaceTextOverlayItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var text: String
    public var startSeconds: Double
    public var durationSeconds: Double
    public var fontSize: Double
    public var colorHex: String
    public var normalizedY: Double
    public var hasBackground: Bool

    public init(
        id: UUID = UUID(),
        text: String,
        startSeconds: Double = 0,
        durationSeconds: Double = 3.0,
        fontSize: Double = 44,
        colorHex: String = "#FFFFFF",
        normalizedY: Double = 0.84,
        hasBackground: Bool = true
    ) {
        self.id = id
        self.text = text
        self.startSeconds = max(0, startSeconds)
        self.durationSeconds = max(0.2, durationSeconds)
        self.fontSize = min(max(fontSize, 20), 96)
        self.colorHex = colorHex
        self.normalizedY = min(max(normalizedY, 0.10), 0.92)
        self.hasBackground = hasBackground
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case text
        case startSeconds
        case durationSeconds
        case fontSize
        case colorHex
        case normalizedY
        case hasBackground
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.startSeconds = max(0, try container.decodeIfPresent(Double.self, forKey: .startSeconds) ?? 0)
        self.durationSeconds = max(0.2, try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 3.0)
        let rawSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 44
        self.fontSize = min(max(rawSize, 20), 96)
        self.colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex) ?? "#FFFFFF"
        let rawY = try container.decodeIfPresent(Double.self, forKey: .normalizedY) ?? 0.84
        self.normalizedY = min(max(rawY, 0.10), 0.92)
        self.hasBackground = try container.decodeIfPresent(Bool.self, forKey: .hasBackground) ?? true
    }

    public var endSeconds: Double {
        startSeconds + max(0.2, durationSeconds)
    }
}

/// Non-destructive multi-clip timeline sequence persisted inside `.veyoproj.json`.
public struct WorkspaceTimelineSequence: Codable, Equatable, Sendable {
    public var clips: [WorkspaceTimelineClip]
    public var isOriginalAudioMuted: Bool
    public var audioClips: [WorkspaceAudioClip]
    public var textOverlays: [WorkspaceTextOverlayItem]

    public static let empty = WorkspaceTimelineSequence(clips: [], isOriginalAudioMuted: false, audioClips: [], textOverlays: [])

    public init(
        clips: [WorkspaceTimelineClip] = [],
        isOriginalAudioMuted: Bool = false,
        audioClips: [WorkspaceAudioClip] = [],
        textOverlays: [WorkspaceTextOverlayItem] = []
    ) {
        self.clips = clips
        self.isOriginalAudioMuted = isOriginalAudioMuted
        self.audioClips = audioClips
        self.textOverlays = textOverlays
    }

    private enum CodingKeys: String, CodingKey {
        case clips
        case isOriginalAudioMuted
        case audioClips
        case textOverlays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.clips = try container.decodeIfPresent([WorkspaceTimelineClip].self, forKey: .clips) ?? []
        self.isOriginalAudioMuted = try container.decodeIfPresent(Bool.self, forKey: .isOriginalAudioMuted) ?? false
        self.audioClips = try container.decodeIfPresent([WorkspaceAudioClip].self, forKey: .audioClips) ?? []
        self.textOverlays = try container.decodeIfPresent([WorkspaceTextOverlayItem].self, forKey: .textOverlays) ?? []
    }

    public func activeTextOverlays(at timelineSeconds: Double) -> [WorkspaceTextOverlayItem] {
        guard timelineSeconds.isFinite, !textOverlays.isEmpty else { return [] }
        return textOverlays.filter { item in
            !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && timelineSeconds >= item.startSeconds
                && timelineSeconds <= item.endSeconds
        }
    }

    public var totalDurationSeconds: Double {
        clips.reduce(0) { $0 + $1.timelineDurationSeconds }
    }

    public struct ActiveAudioHit: Equatable, Sendable {
        public let clip: WorkspaceAudioClip
        public let sourceTimeSeconds: Double
        public let effectiveVolume: Double
    }

    /// Returns the active BGM clip (if any) at the specified timeline timestamp.
    public func activeAudio(at timelineSeconds: Double) -> ActiveAudioHit? {
        guard timelineSeconds.isFinite else { return nil }
        for clip in audioClips {
            if timelineSeconds >= clip.timelineStartSeconds && timelineSeconds <= clip.timelineEndSeconds {
                let offset = timelineSeconds - clip.timelineStartSeconds
                let srcTime = min(clip.sourceEndSeconds, clip.sourceStartSeconds + offset)
                let gain = clip.effectiveVolume(at: timelineSeconds)
                return ActiveAudioHit(
                    clip: clip,
                    sourceTimeSeconds: srcTime,
                    effectiveVolume: gain
                )
            }
        }
        return nil
    }

    public func startTime(for clipID: UUID) -> Double? {
        var cursor: Double = 0
        for clip in clips {
            if clip.id == clipID { return cursor }
            cursor += clip.timelineDurationSeconds
        }
        return nil
    }

    public func endTime(for clipID: UUID) -> Double? {
        guard let start = startTime(for: clipID),
              let clip = clips.first(where: { $0.id == clipID }) else { return nil }
        return start + clip.timelineDurationSeconds
    }

    public struct HitResult: Equatable, Sendable {
        public let clip: WorkspaceTimelineClip
        public let index: Int
        public let clipStartOnTimeline: Double
        public let localTimelineOffset: Double
        public let sourceTimeSeconds: Double
    }

    public func hitTest(timelineSeconds: Double) -> HitResult? {
        guard !clips.isEmpty else { return nil }
        let clamped = max(0, timelineSeconds)
        var cursor: Double = 0
        for (idx, clip) in clips.enumerated() {
            let dur = clip.timelineDurationSeconds
            let end = cursor + dur
            if clamped < end || idx == clips.count - 1 {
                let localOffset = min(max(0, clamped - cursor), dur)
                let srcTime = min(
                    clip.sourceEndSeconds,
                    clip.sourceStartSeconds + localOffset * max(0.25, clip.speed)
                )
                return HitResult(
                    clip: clip,
                    index: idx,
                    clipStartOnTimeline: cursor,
                    localTimelineOffset: localOffset,
                    sourceTimeSeconds: srcTime
                )
            }
            cursor = end
        }
        return nil
    }

    public struct ActiveTransitionHit: Equatable, Sendable {
        public let fromClip: WorkspaceTimelineClip
        public let toClip: WorkspaceTimelineClip
        public let fromIndex: Int
        public let transition: WorkspaceTransitionConfig
        public let windowStart: Double
        public let windowEnd: Double
        public let rawProgress: Double
    }

    /// Returns the active transition window centered on the cut boundary between two adjacent clips.
    public func activeTransition(at timelineSeconds: Double) -> ActiveTransitionHit? {
        guard clips.count >= 2, timelineSeconds.isFinite else { return nil }
        var cursor: Double = 0
        for i in 0..<(clips.count - 1) {
            let fromClip = clips[i]
            let toClip = clips[i + 1]
            let boundary = cursor + fromClip.timelineDurationSeconds
            if let transition = fromClip.resolvedTransition {
                let maxDur = min(fromClip.timelineDurationSeconds, toClip.timelineDurationSeconds) * 0.85
                let effDur = min(max(WorkspaceTransitionConfig.minDurationSeconds, transition.durationSeconds), maxDur)
                if effDur >= 0.05 {
                    let start = boundary - effDur * 0.5
                    let end = boundary + effDur * 0.5
                    if timelineSeconds >= start && timelineSeconds <= end {
                        let raw = min(max((timelineSeconds - start) / effDur, 0.0), 1.0)
                        return ActiveTransitionHit(
                            fromClip: fromClip,
                            toClip: toClip,
                            fromIndex: i,
                            transition: transition,
                            windowStart: start,
                            windowEnd: end,
                            rawProgress: raw
                        )
                    }
                }
            }
            cursor = boundary
        }
        return nil
    }
}

/// Project-level workflow mode controlling whether the multi-clip `Workspace` timeline tab is enabled.
public enum ProjectWorkflowMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case photo
    case video

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .photo: "照片暗房"
        case .video: "视频工作流"
        }
    }

    public var shortBadge: String {
        switch self {
        case .photo: "照片"
        case .video: "视频"
        }
    }

    public var subtitle: String {
        switch self {
        case .photo: "精简界面 · 专注照片调色与遮罩"
        case .video: "完整流程 · 含 Workspace 多片段时间线"
        }
    }

    public var systemImage: String {
        switch self {
        case .photo: "camera.aperture"
        case .video: "film.stack"
        }
    }
}

/// Per-device LAN sync ledger entry stored inside a project to keep Mac & Windows sync state isolated.
public struct DeviceSyncRecord: Codable, Equatable, Hashable, Sendable {
    public var deviceID: String
    public var deviceName: String
    public var platform: LANSyncPlatform
    public var lastSyncedAt: Date
    public var lastSyncedItemCount: Int

    public init(
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        lastSyncedAt: Date,
        lastSyncedItemCount: Int
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.lastSyncedAt = lastSyncedAt
        self.lastSyncedItemCount = max(0, lastSyncedItemCount)
    }
}

/// Pure-index project file referencing external USB-C / Files / Photos media with zero file duplication.
public struct VeyoProject: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var albumSyncID: UUID
    public var name: String
    public var workflowMode: ProjectWorkflowMode
    public let createdAt: Date
    public var updatedAt: Date
    public var folderBookmarks: [String: Data]
    public var entries: [ProjectMediaEntry]
    public var coverEntryID: UUID?
    public var workspaceTimeline: WorkspaceTimelineSequence
    public var lastSyncedToMacAt: Date?
    public var lastSyncedMacName: String?
    public var deviceSyncLedgers: [String: DeviceSyncRecord]

    public init(
        id: UUID = UUID(),
        albumSyncID: UUID? = nil,
        name: String,
        workflowMode: ProjectWorkflowMode = .video,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        folderBookmarks: [String: Data] = [:],
        entries: [ProjectMediaEntry] = [],
        coverEntryID: UUID? = nil,
        workspaceTimeline: WorkspaceTimelineSequence = .empty,
        lastSyncedToMacAt: Date? = nil,
        lastSyncedMacName: String? = nil,
        deviceSyncLedgers: [String: DeviceSyncRecord] = [:]
    ) {
        self.id = id
        self.albumSyncID = albumSyncID ?? id
        self.name = name
        self.workflowMode = workflowMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.folderBookmarks = folderBookmarks
        self.entries = entries
        self.coverEntryID = coverEntryID
        self.workspaceTimeline = workspaceTimeline
        self.lastSyncedToMacAt = lastSyncedToMacAt
        self.lastSyncedMacName = lastSyncedMacName
        self.deviceSyncLedgers = deviceSyncLedgers
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case albumSyncID
        case name
        case workflowMode
        case createdAt
        case updatedAt
        case folderBookmarks
        case entries
        case coverEntryID
        case workspaceTimeline
        case lastSyncedToMacAt
        case lastSyncedMacName
        case deviceSyncLedgers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decode(UUID.self, forKey: .id)
        self.id = decodedID
        self.albumSyncID = try container.decodeIfPresent(UUID.self, forKey: .albumSyncID) ?? decodedID
        self.name = try container.decode(String.self, forKey: .name)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.folderBookmarks = try container.decodeIfPresent([String: Data].self, forKey: .folderBookmarks) ?? [:]
        let decodedEntries = try container.decodeIfPresent([ProjectMediaEntry].self, forKey: .entries) ?? []
        self.entries = decodedEntries
        self.coverEntryID = try container.decodeIfPresent(UUID.self, forKey: .coverEntryID)
        let decodedTimeline = try container.decodeIfPresent(WorkspaceTimelineSequence.self, forKey: .workspaceTimeline) ?? .empty
        self.workspaceTimeline = decodedTimeline
        self.lastSyncedToMacAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncedToMacAt)
        self.lastSyncedMacName = try container.decodeIfPresent(String.self, forKey: .lastSyncedMacName)
        self.deviceSyncLedgers = try container.decodeIfPresent([String: DeviceSyncRecord].self, forKey: .deviceSyncLedgers) ?? [:]
        if let explicitMode = try container.decodeIfPresent(ProjectWorkflowMode.self, forKey: .workflowMode) {
            self.workflowMode = explicitMode
        } else if !decodedEntries.isEmpty && decodedEntries.allSatisfy({ $0.assetType == .photo }) && decodedTimeline.clips.isEmpty {
            self.workflowMode = .photo
        } else {
            self.workflowMode = .video
        }
    }

    public mutating func recordSync(
        deviceID: String,
        deviceName: String,
        platform: LANSyncPlatform,
        syncedAt: Date = Date(),
        itemCount: Int? = nil
    ) {
        let trimmedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? platform.displayName : trimmedName
        let count = max(0, itemCount ?? entries.count)
        deviceSyncLedgers[deviceID] = DeviceSyncRecord(
            deviceID: deviceID,
            deviceName: resolvedName,
            platform: platform,
            lastSyncedAt: syncedAt,
            lastSyncedItemCount: count
        )
        if platform == .macOS {
            lastSyncedToMacAt = syncedAt
            lastSyncedMacName = resolvedName
        }
    }

    public func hasLocalChangesSinceSync(for deviceID: String) -> Bool {
        guard let ledger = deviceSyncLedgers[deviceID] else { return true }
        if entries.count != ledger.lastSyncedItemCount { return true }
        let threshold = ledger.lastSyncedAt.addingTimeInterval(0.5)
        for entry in entries {
            if let r = entry.ratingUpdatedAt, r > threshold { return true }
            if let g = entry.gradeUpdatedAt, g > threshold { return true }
            if let e = entry.editedAt, e > threshold { return true }
        }
        return false
    }

    /// Trims leading/trailing whitespace and returns `nil` when blank (enforcing mandatory naming).
    public static func validatedName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
