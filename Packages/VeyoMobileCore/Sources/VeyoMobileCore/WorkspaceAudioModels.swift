import Foundation

/// Origin of an audio clip placed on the Workspace music track.
public enum WorkspaceAudioSourceKind: String, Codable, Equatable, Hashable, Sendable {
    case localFile
    case extractedFromVideo
    case googleDrivePublic
    case flowMusic

    public var displayBadge: String {
        switch self {
        case .localFile: "本地文件"
        case .extractedFromVideo: "视频提取"
        case .googleDrivePublic: "Google Drive"
        case .flowMusic: "Flow Music"
        }
    }
}

/// A single non-destructive audio clip placed on the Workspace music track.
public struct WorkspaceAudioClip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var artist: String?
    public var sourceKind: WorkspaceAudioSourceKind
    /// Path relative to the app's persistent music storage root (`Application Support/VeyoMobile/Music/`).
    public var localRelativePath: String
    /// Optional catalog track identifier (e.g. Google Drive track ID or Flow Music ID).
    public var remoteCatalogID: String?
    /// Placement offset on the Workspace timeline (seconds from 00:00).
    public var timelineStartSeconds: Double
    /// In-point within the source audio file (seconds).
    public var sourceStartSeconds: Double
    /// Out-point within the source audio file (seconds).
    public var sourceEndSeconds: Double
    /// Total duration of the underlying audio file (seconds).
    public var sourceTotalDurationSeconds: Double
    /// Linear gain multiplier (`0.0 ... 1.0`).
    public var volume: Double
    /// Fade-in duration in seconds (`0.0 ... 5.0`).
    public var fadeInSeconds: Double
    /// Fade-out duration in seconds (`0.0 ... 5.0`).
    public var fadeOutSeconds: Double
    /// Normalized waveform peaks (`0.0 ... 1.0`) for lightweight timeline rendering.
    public var waveformPeaks: [Float]
    /// Optional offline beat & climax analysis cached for adaptive beat-sync editing.
    public var beatAnalysis: WorkspaceAudioBeatAnalysis?

    public init(
        id: UUID = UUID(),
        title: String,
        artist: String? = nil,
        sourceKind: WorkspaceAudioSourceKind = .localFile,
        localRelativePath: String,
        remoteCatalogID: String? = nil,
        timelineStartSeconds: Double = 0,
        sourceStartSeconds: Double = 0,
        sourceEndSeconds: Double,
        sourceTotalDurationSeconds: Double,
        volume: Double = 0.85,
        fadeInSeconds: Double = 0,
        fadeOutSeconds: Double = 0,
        waveformPeaks: [Float] = [],
        beatAnalysis: WorkspaceAudioBeatAnalysis? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.sourceKind = sourceKind
        self.localRelativePath = localRelativePath
        self.remoteCatalogID = remoteCatalogID
        self.timelineStartSeconds = max(0, timelineStartSeconds)
        let safeTotal = max(0.2, sourceTotalDurationSeconds)
        let safeStart = min(max(0, sourceStartSeconds), max(0, safeTotal - 0.2))
        let safeEnd = min(max(safeStart + 0.2, sourceEndSeconds), safeTotal)
        self.sourceStartSeconds = safeStart
        self.sourceEndSeconds = safeEnd
        self.sourceTotalDurationSeconds = safeTotal
        self.volume = min(max(volume, 0.0), 1.0)
        self.fadeInSeconds = min(max(fadeInSeconds, 0.0), 5.0)
        self.fadeOutSeconds = min(max(fadeOutSeconds, 0.0), 5.0)
        self.waveformPeaks = waveformPeaks
        self.beatAnalysis = beatAnalysis
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case sourceKind
        case localRelativePath
        case remoteCatalogID
        case timelineStartSeconds
        case sourceStartSeconds
        case sourceEndSeconds
        case sourceTotalDurationSeconds
        case volume
        case fadeInSeconds
        case fadeOutSeconds
        case waveformPeaks
        case beatAnalysis
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "背景音乐"
        self.artist = try container.decodeIfPresent(String.self, forKey: .artist)
        self.sourceKind = try container.decodeIfPresent(WorkspaceAudioSourceKind.self, forKey: .sourceKind) ?? .localFile
        self.localRelativePath = try container.decode(String.self, forKey: .localRelativePath)
        self.remoteCatalogID = try container.decodeIfPresent(String.self, forKey: .remoteCatalogID)
        self.timelineStartSeconds = max(0, try container.decodeIfPresent(Double.self, forKey: .timelineStartSeconds) ?? 0)
        let decodedStart = max(0, try container.decodeIfPresent(Double.self, forKey: .sourceStartSeconds) ?? 0)
        let decodedEnd = try container.decodeIfPresent(Double.self, forKey: .sourceEndSeconds) ?? (decodedStart + 10.0)
        let decodedTotal = max(decodedEnd, try container.decodeIfPresent(Double.self, forKey: .sourceTotalDurationSeconds) ?? decodedEnd)
        self.sourceTotalDurationSeconds = max(0.2, decodedTotal)
        self.sourceStartSeconds = min(decodedStart, max(0, self.sourceTotalDurationSeconds - 0.2))
        self.sourceEndSeconds = min(max(self.sourceStartSeconds + 0.2, decodedEnd), self.sourceTotalDurationSeconds)
        self.volume = min(max(try container.decodeIfPresent(Double.self, forKey: .volume) ?? 0.85, 0.0), 1.0)
        self.fadeInSeconds = min(max(try container.decodeIfPresent(Double.self, forKey: .fadeInSeconds) ?? 0, 0.0), 5.0)
        self.fadeOutSeconds = min(max(try container.decodeIfPresent(Double.self, forKey: .fadeOutSeconds) ?? 0, 0.0), 5.0)
        self.waveformPeaks = try container.decodeIfPresent([Float].self, forKey: .waveformPeaks) ?? []
        self.beatAnalysis = try container.decodeIfPresent(WorkspaceAudioBeatAnalysis.self, forKey: .beatAnalysis)
    }

    public var timelineDurationSeconds: Double {
        max(0.2, sourceEndSeconds - sourceStartSeconds)
    }

    public var timelineEndSeconds: Double {
        timelineStartSeconds + timelineDurationSeconds
    }

    /// Computes effective linear gain at a given timeline timestamp, applying fade-in / fade-out ramps.
    public func effectiveVolume(at timelineSeconds: Double) -> Double {
        let localOffset = timelineSeconds - timelineStartSeconds
        let dur = timelineDurationSeconds
        guard localOffset >= 0, localOffset <= dur else { return 0 }
        var gain = volume
        let effFadeIn = min(fadeInSeconds, dur * 0.5)
        if effFadeIn > 0.01, localOffset < effFadeIn {
            gain *= max(0, min(1, localOffset / effFadeIn))
        }
        let effFadeOut = min(fadeOutSeconds, dur * 0.5)
        let remaining = dur - localOffset
        if effFadeOut > 0.01, remaining < effFadeOut {
            gain *= max(0, min(1, remaining / effFadeOut))
        }
        return min(max(gain, 0.0), 1.0)
    }
}

/// A single music track advertised by a cloud catalog (Google Drive public folder or future Flow Music provider).
public struct WorkspaceMusicCatalogEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var artist: String?
    public var category: String?
    public var mood: String?
    public var durationSeconds: Double?
    public var bpm: Int?
    public var driveFileID: String?
    public var downloadURL: String?
    public var fileExtension: String?
    public var sourceTag: String?

    public init(
        id: String,
        title: String,
        artist: String? = nil,
        category: String? = nil,
        mood: String? = nil,
        durationSeconds: Double? = nil,
        bpm: Int? = nil,
        driveFileID: String? = nil,
        downloadURL: String? = nil,
        fileExtension: String? = nil,
        sourceTag: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.category = category
        self.mood = mood
        self.durationSeconds = durationSeconds
        self.bpm = bpm
        self.driveFileID = driveFileID
        self.downloadURL = downloadURL
        self.fileExtension = fileExtension
        self.sourceTag = sourceTag
    }

    public var resolvedDownloadURL: URL? {
        if let fileID = driveFileID?.trimmingCharacters(in: .whitespacesAndNewlines), !fileID.isEmpty {
            return GoogleDriveURLResolver.directDownloadURL(from: fileID)
        }
        if let raw = downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return GoogleDriveURLResolver.directDownloadURL(from: raw) ?? URL(string: raw)
        }
        return nil
    }

    public var resolvedFileExtension: String {
        if let ext = fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")), !ext.isEmpty {
            return ext.lowercased()
        }
        if let urlStr = downloadURL, let url = URL(string: urlStr) {
            let ext = url.pathExtension.lowercased()
            if ["mp3", "m4a", "wav", "aac", "flac", "aiff"].contains(ext) {
                return ext
            }
        }
        return "m4a"
    }

    public var resolvedSourceKind: WorkspaceAudioSourceKind {
        if let tag = sourceTag?.lowercased(), tag.contains("flow") {
            return .flowMusic
        }
        return .googleDrivePublic
    }
}

/// JSON manifest hosted in the user's public Google Drive shared folder (`catalog.json`).
public struct WorkspaceMusicCatalogDocument: Codable, Equatable, Sendable {
    public var version: Int
    public var name: String?
    public var updatedAt: String?
    public var tracks: [WorkspaceMusicCatalogEntry]

    public init(
        version: Int = 1,
        name: String? = nil,
        updatedAt: String? = nil,
        tracks: [WorkspaceMusicCatalogEntry] = []
    ) {
        self.version = version
        self.name = name
        self.updatedAt = updatedAt
        self.tracks = tracks
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case name
        case updatedAt
        case tracks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        self.tracks = try container.decodeIfPresent([WorkspaceMusicCatalogEntry].self, forKey: .tracks) ?? []
    }
}

/// Pluggable music catalog provider protocol (implemented by Google Drive public folder now,
/// and extensible to OAuth Google Drive or Google Flow Music later).
public protocol WorkspaceMusicCatalogProvider: Sendable {
    var providerName: String { get }
    func fetchCatalog() async throws -> WorkspaceMusicCatalogDocument
}

/// Converts Google Drive share links or raw file IDs into direct download URLs using `URLComponents`.
public enum GoogleDriveURLResolver {
    /// Extracts the Google Drive file ID from common share link formats or a bare file ID.
    public static func extractFileID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Pattern 1: /file/d/<FILE_ID>/view
        if let range = trimmed.range(of: "/file/d/") {
            let after = trimmed[range.upperBound...]
            let id = after.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if !id.isEmpty { return String(id) }
        }

        // Pattern 2: query item ?id=<FILE_ID>
        if let components = URLComponents(string: trimmed),
           let host = components.host?.lowercased(),
           host.contains("google.com"),
           let idItem = components.queryItems?.first(where: { $0.name == "id" }),
           let value = idItem.value,
           !value.isEmpty {
            return value
        }

        // Pattern 3: Bare Drive file ID (no scheme, no spaces, >= 16 valid chars)
        if !trimmed.contains("://") && !trimmed.contains("/") && !trimmed.contains(" ") && trimmed.count >= 16 {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
            if trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                return trimmed
            }
        }

        return nil
    }

    /// Returns a direct download URL for a Google Drive share link, bare file ID, or standard HTTPS URL.
    public static func directDownloadURL(from input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let fileID = extractFileID(from: trimmed) {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "drive.usercontent.google.com"
            components.path = "/download"
            components.queryItems = [
                URLQueryItem(name: "id", value: fileID),
                URLQueryItem(name: "export", value: "download"),
                URLQueryItem(name: "confirm", value: "t")
            ]
            return components.url
        }
        return URL(string: trimmed)
    }

    /// Alternate legacy direct download endpoint used as fallback if the primary endpoint fails.
    public static func fallbackDirectDownloadURL(from input: String) -> URL? {
        guard let fileID = extractFileID(from: input) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "drive.google.com"
        components.path = "/uc"
        components.queryItems = [
            URLQueryItem(name: "export", value: "download"),
            URLQueryItem(name: "id", value: fileID),
            URLQueryItem(name: "confirm", value: "t")
        ]
        return components.url
    }
}

/// Persistent item stored in the user's local Veyo Music Library (`Application Support/VeyoMobile/Music/library.json`).
public struct LocalMusicLibraryItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var artist: String?
    public var category: String
    public var isFavorite: Bool
    public var sourceKind: WorkspaceAudioSourceKind
    public var localRelativePath: String
    public var remoteCatalogID: String?
    public var sourceURLString: String?
    public var durationSeconds: Double
    public var fileSizeBytes: Int64
    public var waveformPeaks: [Float]
    public var addedAt: Date

    public static let defaultCategory = "未分类"
    public static let suggestedCategories: [String] = ["Flow AI", "Vlog", "电影感", "旅拍", "人像", "未分类"]

    public init(
        id: UUID = UUID(),
        title: String,
        artist: String? = nil,
        category: String = LocalMusicLibraryItem.defaultCategory,
        isFavorite: Bool = false,
        sourceKind: WorkspaceAudioSourceKind = .localFile,
        localRelativePath: String,
        remoteCatalogID: String? = nil,
        sourceURLString: String? = nil,
        durationSeconds: Double,
        fileSizeBytes: Int64 = 0,
        waveformPeaks: [Float] = [],
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        let trimmedCat = category.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = trimmedCat.isEmpty ? Self.defaultCategory : trimmedCat
        self.isFavorite = isFavorite
        self.sourceKind = sourceKind
        self.localRelativePath = localRelativePath
        self.remoteCatalogID = remoteCatalogID
        self.sourceURLString = sourceURLString
        self.durationSeconds = max(0.2, durationSeconds)
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.waveformPeaks = waveformPeaks
        self.addedAt = addedAt
    }

    /// Creates a zero-copy `WorkspaceAudioClip` referencing this local library audio file.
    public func makeWorkspaceAudioClip(preferredTimelineDuration: Double? = nil) -> WorkspaceAudioClip {
        let initialEnd: Double
        if let preferred = preferredTimelineDuration, preferred >= 1.0 {
            initialEnd = min(durationSeconds, preferred)
        } else {
            initialEnd = durationSeconds
        }
        return WorkspaceAudioClip(
            title: title,
            artist: artist,
            sourceKind: sourceKind,
            localRelativePath: localRelativePath,
            remoteCatalogID: remoteCatalogID,
            timelineStartSeconds: 0,
            sourceStartSeconds: 0,
            sourceEndSeconds: max(0.2, initialEnd),
            sourceTotalDurationSeconds: durationSeconds,
            volume: 0.85,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            waveformPeaks: waveformPeaks
        )
    }
}

/// Persisted JSON index for the user's local Music Library.
public struct LocalMusicLibraryIndex: Codable, Equatable, Sendable {
    public var version: Int
    public var items: [LocalMusicLibraryItem]
    public var customCategories: [String]

    public init(
        version: Int = 1,
        items: [LocalMusicLibraryItem] = [],
        customCategories: [String] = []
    ) {
        self.version = version
        self.items = items
        self.customCategories = customCategories
    }
}

/// A 3D `.cube` LUT advertised in the unified Google Drive `manifest.json`.
public struct VeyoCloudLUTEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var category: String?
    public var inputSpace: String?
    public var driveFileID: String?
    public var downloadURL: String?

    public init(
        id: String,
        title: String,
        category: String? = nil,
        inputSpace: String? = nil,
        driveFileID: String? = nil,
        downloadURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.inputSpace = inputSpace
        self.driveFileID = driveFileID
        self.downloadURL = downloadURL
    }

    public var resolvedDownloadURL: URL? {
        if let fileID = driveFileID?.trimmingCharacters(in: .whitespacesAndNewlines), !fileID.isEmpty {
            return GoogleDriveURLResolver.directDownloadURL(from: fileID)
        }
        if let raw = downloadURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return GoogleDriveURLResolver.directDownloadURL(from: raw) ?? URL(string: raw)
        }
        return nil
    }
}

/// A color-grading preset advertised in the unified Google Drive `manifest.json`.
public struct VeyoCloudPresetEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var category: String?
    public var target: String?
    public var summary: String?
    public var driveFileID: String?
    public var downloadURL: String?

    public init(
        id: String,
        title: String,
        category: String? = nil,
        target: String? = nil,
        summary: String? = nil,
        driveFileID: String? = nil,
        downloadURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.target = target
        self.summary = summary
        self.driveFileID = driveFileID
        self.downloadURL = downloadURL
    }
}

/// Unified Google Drive Master Manifest (`manifest.json`) governing Music, LUTs, Presets, and Smart Templates.
/// Backward-compatible with legacy music-only `catalog.json` (`tracks` key).
public struct VeyoCloudAssetManifest: Codable, Equatable, Sendable {
    public var version: Int
    public var name: String?
    public var updatedAt: String?
    public var music: [WorkspaceMusicCatalogEntry]
    public var luts: [VeyoCloudLUTEntry]
    public var presets: [VeyoCloudPresetEntry]
    public var templates: [VeyoSmartTemplate]

    public init(
        version: Int = 1,
        name: String? = nil,
        updatedAt: String? = nil,
        music: [WorkspaceMusicCatalogEntry] = [],
        luts: [VeyoCloudLUTEntry] = [],
        presets: [VeyoCloudPresetEntry] = [],
        templates: [VeyoSmartTemplate] = []
    ) {
        self.version = version
        self.name = name
        self.updatedAt = updatedAt
        self.music = music
        self.luts = luts
        self.presets = presets
        self.templates = templates
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case name
        case updatedAt
        case music
        case tracks
        case luts
        case presets
        case templates
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        let explicitMusic = try container.decodeIfPresent([WorkspaceMusicCatalogEntry].self, forKey: .music)
        let legacyTracks = try container.decodeIfPresent([WorkspaceMusicCatalogEntry].self, forKey: .tracks)
        self.music = explicitMusic ?? legacyTracks ?? []
        self.luts = try container.decodeIfPresent([VeyoCloudLUTEntry].self, forKey: .luts) ?? []
        self.presets = try container.decodeIfPresent([VeyoCloudPresetEntry].self, forKey: .presets) ?? []
        self.templates = try container.decodeIfPresent([VeyoSmartTemplate].self, forKey: .templates) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encode(music, forKey: .music)
        try container.encode(luts, forKey: .luts)
        try container.encode(presets, forKey: .presets)
        try container.encode(templates, forKey: .templates)
    }
}

// MARK: - Adaptive Audio Beat-Sync Models

/// Semantic tier of a detected musical marker on a Workspace audio track.
public enum WorkspaceBeatKind: String, Codable, Equatable, Hashable, Sendable {
    /// Standard rhythmic pulse on the beat grid.
    case beat
    /// Strong downbeat (e.g. beat 1 of a 4/4 bar).
    case downbeat
    /// High-energy climax / drop / transient burst.
    case peak
}

/// A single beat, downbeat, or climax marker detected in source audio seconds.
public struct WorkspaceBeatMarker: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    /// Timestamp within the source audio file (seconds from 0.0).
    public var timeSeconds: Double
    public var kind: WorkspaceBeatKind
    /// Normalized prominence (`0.0 ... 1.0`).
    public var strength: Float
    /// Allows users to manually mute or re-enable individual markers.
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        timeSeconds: Double,
        kind: WorkspaceBeatKind,
        strength: Float,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.timeSeconds = max(0, timeSeconds)
        self.kind = kind
        self.strength = min(max(strength, 0), 1)
        self.isEnabled = isEnabled
    }
}

/// Suggested musical entry point (e.g. first downbeat or main drop) for quick one-tap cueing.
public struct WorkspaceMusicEntrySuggestion: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var label: String
    public var timeSeconds: Double

    public init(id: String, label: String, timeSeconds: Double) {
        self.id = id
        self.label = label
        self.timeSeconds = max(0, timeSeconds)
    }
}

/// Adaptive cutting rhythm strategy chosen by the editor (never forces rigid every-beat cuts).
public enum WorkspaceBeatSyncMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case everyNBeats
    case peakDrops
    case progressive
    case markersOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .everyNBeats: "按节拍"
        case .peakDrops: "高潮点"
        case .progressive: "前松后紧"
        case .markersOnly: "仅打点"
        }
    }

    public var subtitle: String {
        switch self {
        case .everyNBeats: "每 N 拍切一次，节奏稳健"
        case .peakDrops: "只在强高潮/鼓点爆发处切镜"
        case .progressive: "前奏舒缓，进高潮自动加密卡点"
        case .markersOnly: "仅在音轨显示参考点，不改片段"
        }
    }

    public var systemImage: String {
        switch self {
        case .everyNBeats: "metronome"
        case .peakDrops: "bolt.fill"
        case .progressive: "chart.line.uptrend.xyaxis"
        case .markersOnly: "mappin.and.ellipse"
        }
    }
}

/// User-adjustable beat-sync parameters applied to the Workspace timeline.
public struct WorkspaceBeatSyncConfig: Codable, Equatable, Hashable, Sendable {
    public var mode: WorkspaceBeatSyncMode
    /// Cut every `beatStep` beats when `mode == .everyNBeats` (e.g. 1, 2, 4, 8).
    public var beatStep: Int
    /// Cut every `peakStep` peaks when `mode == .peakDrops` (e.g. 1, 2, 3).
    public var peakStep: Int
    /// Normalized threshold (`0.25 ... 0.90`) for qualifying peak/drop markers.
    public var peakSensitivity: Double
    /// Visual lead/lag offset in milliseconds (`-80 ... +80`; `-30ms` feels snappiest to human vision).
    public var visualOffsetMs: Double
    /// Minimum allowed duration for aligned video clips (seconds).
    public var minVideoClipSeconds: Double
    /// Minimum allowed duration for aligned photo clips (seconds).
    public var minPhotoClipSeconds: Double
    /// Gently slows a slightly short video clip (down to 0.65x) so it reaches the target beat cleanly.
    public var allowAutoSpeedFit: Bool
    /// Automatically attaches a punchy transition when a cut lands on a climax peak.
    public var autoClimaxTransition: Bool
    /// Built-in transition effect ID applied at climax cuts (`light_bloom`, `zoom_blur`, `cross_dissolve`, `dip_to_black`).
    public var climaxTransitionEffectID: String
    /// Magnetically snaps manual clip trim handles to nearby beat/peak markers (`±0.10s`).
    public var snapToBeatsEnabled: Bool

    public static let climaxTransitionChoices: [(id: String, name: String)] = [
        ("light_bloom", "闪白光晕"),
        ("zoom_blur", "缩放模糊"),
        ("cross_dissolve", "柔和叠化"),
        ("dip_to_black", "黑场过渡")
    ]

    public static let `default` = WorkspaceBeatSyncConfig(
        mode: .everyNBeats,
        beatStep: 2,
        peakStep: 1,
        peakSensitivity: 0.55,
        visualOffsetMs: -30,
        minVideoClipSeconds: 0.8,
        minPhotoClipSeconds: 0.5,
        allowAutoSpeedFit: true,
        autoClimaxTransition: false,
        climaxTransitionEffectID: "light_bloom",
        snapToBeatsEnabled: true
    )

    public init(
        mode: WorkspaceBeatSyncMode = .everyNBeats,
        beatStep: Int = 2,
        peakStep: Int = 1,
        peakSensitivity: Double = 0.55,
        visualOffsetMs: Double = -30,
        minVideoClipSeconds: Double = 0.8,
        minPhotoClipSeconds: Double = 0.5,
        allowAutoSpeedFit: Bool = true,
        autoClimaxTransition: Bool = false,
        climaxTransitionEffectID: String = "light_bloom",
        snapToBeatsEnabled: Bool = true
    ) {
        self.mode = mode
        self.beatStep = min(max(beatStep, 1), 8)
        self.peakStep = min(max(peakStep, 1), 4)
        self.peakSensitivity = min(max(peakSensitivity, 0.25), 0.90)
        self.visualOffsetMs = min(max(visualOffsetMs, -80), 80)
        self.minVideoClipSeconds = max(0.3, minVideoClipSeconds)
        self.minPhotoClipSeconds = max(0.25, minPhotoClipSeconds)
        self.allowAutoSpeedFit = allowAutoSpeedFit
        self.autoClimaxTransition = autoClimaxTransition
        self.climaxTransitionEffectID = climaxTransitionEffectID.isEmpty ? "light_bloom" : climaxTransitionEffectID
        self.snapToBeatsEnabled = snapToBeatsEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case beatStep
        case peakStep
        case peakSensitivity
        case visualOffsetMs
        case minVideoClipSeconds
        case minPhotoClipSeconds
        case allowAutoSpeedFit
        case autoClimaxTransition
        case climaxTransitionEffectID
        case snapToBeatsEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = try container.decodeIfPresent(WorkspaceBeatSyncMode.self, forKey: .mode) ?? .everyNBeats
        self.beatStep = min(max(try container.decodeIfPresent(Int.self, forKey: .beatStep) ?? 2, 1), 8)
        self.peakStep = min(max(try container.decodeIfPresent(Int.self, forKey: .peakStep) ?? 1, 1), 4)
        self.peakSensitivity = min(max(try container.decodeIfPresent(Double.self, forKey: .peakSensitivity) ?? 0.55, 0.25), 0.90)
        self.visualOffsetMs = min(max(try container.decodeIfPresent(Double.self, forKey: .visualOffsetMs) ?? -30, -80), 80)
        self.minVideoClipSeconds = max(0.3, try container.decodeIfPresent(Double.self, forKey: .minVideoClipSeconds) ?? 0.8)
        self.minPhotoClipSeconds = max(0.25, try container.decodeIfPresent(Double.self, forKey: .minPhotoClipSeconds) ?? 0.5)
        self.allowAutoSpeedFit = try container.decodeIfPresent(Bool.self, forKey: .allowAutoSpeedFit) ?? true
        self.autoClimaxTransition = try container.decodeIfPresent(Bool.self, forKey: .autoClimaxTransition) ?? false
        self.climaxTransitionEffectID = try container.decodeIfPresent(String.self, forKey: .climaxTransitionEffectID) ?? "light_bloom"
        self.snapToBeatsEnabled = try container.decodeIfPresent(Bool.self, forKey: .snapToBeatsEnabled) ?? true
    }
}

/// Dynamic storyboard plan generated from real music beats/climax drops for a Smart Template.
public struct DynamicBeatTemplatePlan: Equatable, Sendable {
    public let slots: [SmartTemplateSlot]
    /// Zero-based indices of slots whose outgoing cut lands on a climax peak.
    public let climaxSlotIndices: Set<Int>

    public init(slots: [SmartTemplateSlot], climaxSlotIndices: Set<Int> = []) {
        self.slots = slots
        self.climaxSlotIndices = climaxSlotIndices
    }

    public var totalDurationSeconds: Double {
        slots.reduce(0) { $0 + $1.durationSeconds }
    }
}

/// Cached offline audio analysis result (BPM + tiered beat/downbeat/peak markers + entry suggestions).
public struct WorkspaceAudioBeatAnalysis: Codable, Equatable, Hashable, Sendable {
    public var bpm: Double
    public var markers: [WorkspaceBeatMarker]
    public var recommendedEntries: [WorkspaceMusicEntrySuggestion]

    public init(
        bpm: Double,
        markers: [WorkspaceBeatMarker],
        recommendedEntries: [WorkspaceMusicEntrySuggestion] = []
    ) {
        self.bpm = bpm
        self.markers = markers.sorted { $0.timeSeconds < $1.timeSeconds }
        self.recommendedEntries = recommendedEntries
    }

    public var beatCount: Int {
        markers.filter { $0.isEnabled && ($0.kind == .beat || $0.kind == .downbeat) }.count
    }

    public var peakCount: Int {
        markers.filter { $0.isEnabled && $0.kind == .peak }.count
    }

    /// Returns `true` when `sourceTimeSeconds` falls within `tolerance` of an active climax peak.
    public func isNearClimaxPeak(
        sourceTimeSeconds: Double,
        tolerance: Double = 0.28,
        sensitivity: Double = 0.55
    ) -> Bool {
        let threshold = Float(max(0.15, 1.05 - sensitivity))
        let peaks = markers.filter { $0.isEnabled && $0.kind == .peak }
        let qualifying = peaks.filter { $0.strength >= threshold }
        let pool = qualifying.isEmpty ? peaks : qualifying
        return pool.contains { abs($0.timeSeconds - sourceTimeSeconds) <= tolerance }
    }

    /// Finds the nearest enabled beat/downbeat/peak marker in timeline seconds within `tolerance`.
    public func nearestEnabledMarkerTimelineTime(
        near timelineSeconds: Double,
        audioTimelineStart: Double,
        audioSourceStart: Double,
        tolerance: Double = 0.10
    ) -> Double? {
        var bestTime: Double?
        var bestScore: Double = .greatestFiniteMagnitude
        for marker in markers where marker.isEnabled && marker.timeSeconds >= audioSourceStart - 0.05 {
            let t = audioTimelineStart + (marker.timeSeconds - audioSourceStart)
            let dist = abs(t - timelineSeconds)
            guard dist <= tolerance else { continue }
            // Slightly prefer climax peaks and bar downbeats when two markers are nearly equidistant
            let priorityBias: Double = switch marker.kind {
            case .peak: -0.015
            case .downbeat: -0.008
            case .beat: 0
            }
            let score = dist + priorityBias
            if score < bestScore {
                bestScore = score
                bestTime = t
            }
        }
        return bestTime
    }

    /// Dynamically generates storyboard `SmartTemplateSlot`s from real beats/climax drops for a Smart Template.
    public func generateDynamicTemplatePlan(
        baseTemplate: VeyoSmartTemplate,
        entrySeconds: Double,
        targetDurationSeconds: Double,
        config: WorkspaceBeatSyncConfig
    ) -> DynamicBeatTemplatePlan {
        var effectiveConfig = config
        if effectiveConfig.mode == .markersOnly {
            effectiveConfig.mode = .everyNBeats
        }
        let rawOffsets = selectedCutOffsets(
            entrySeconds: entrySeconds,
            maxWindowSeconds: max(3.0, targetDurationSeconds),
            config: effectiveConfig
        )
        guard !rawOffsets.isEmpty else {
            return DynamicBeatTemplatePlan(slots: baseTemplate.slots, climaxSlotIndices: [])
        }

        let minSlotDur = baseTemplate.isPhotoOnly
            ? max(0.5, effectiveConfig.minPhotoClipSeconds)
            : max(0.65, effectiveConfig.minVideoClipSeconds)
        let offsetSec = effectiveConfig.visualOffsetMs / 1000.0
        let maxSlots = 20

        var slots: [SmartTemplateSlot] = []
        var climaxIndices: Set<Int> = []
        var cursor: Double = 0

        for cutOffset in rawOffsets {
            guard slots.count < maxSlots else { break }
            let segDur = cutOffset - cursor
            guard segDur >= minSlotDur else { continue }

            let slotIndex = slots.count
            let templateRef: SmartTemplateSlot? = baseTemplate.slots.isEmpty
                ? nil
                : baseTemplate.slots[slotIndex % baseTemplate.slots.count]
            let requirement = templateRef?.mediaRequirement ?? .any
            let speed = requirement == .photo ? 1.0 : (templateRef?.speed ?? 1.0)
            let cutSourceTime = entrySeconds + cutOffset - offsetSec
            let isClimaxCut = isNearClimaxPeak(
                sourceTimeSeconds: cutSourceTime,
                tolerance: 0.28,
                sensitivity: effectiveConfig.peakSensitivity
            )

            let label: String
            if slotIndex == 0 {
                label = "开场入镜"
            } else if isClimaxCut {
                label = "高潮爆发"
            } else {
                label = "卡点镜头 \(slotIndex + 1)"
            }

            let legacyTransition: WorkspaceTransitionStyle = (isClimaxCut && effectiveConfig.autoClimaxTransition)
                ? .crossDissolve
                : .none

            slots.append(SmartTemplateSlot(
                id: "beat_slot_\(slotIndex + 1)",
                label: label,
                mediaRequirement: requirement,
                durationSeconds: (segDur * 100).rounded() / 100,
                speed: speed,
                transitionToNext: legacyTransition,
                transitionDurationSeconds: 0.35
            ))
            if isClimaxCut {
                climaxIndices.insert(slotIndex)
            }
            cursor = cutOffset
        }

        if slots.isEmpty {
            return DynamicBeatTemplatePlan(slots: baseTemplate.slots, climaxSlotIndices: [])
        }

        // Remove outgoing transition on the final slot and polish its label
        let lastIdx = slots.count - 1
        slots[lastIdx].transitionToNext = .none
        climaxIndices.remove(lastIdx)
        if slots.count >= 3 && slots[lastIdx].label.hasPrefix("卡点镜头") {
            slots[lastIdx].label = "尾拍收束"
        }

        return DynamicBeatTemplatePlan(slots: slots, climaxSlotIndices: climaxIndices)
    }

    /// Computes timeline-relative cut offsets (seconds after `entrySeconds`) for the requested strategy.
    public func selectedCutOffsets(
        entrySeconds: Double,
        maxWindowSeconds: Double,
        config: WorkspaceBeatSyncConfig
    ) -> [Double] {
        guard maxWindowSeconds > 0.2 else { return [] }
        let offsetSec = config.visualOffsetMs / 1000.0
        let activeMarkers = markers.filter {
            $0.isEnabled && $0.timeSeconds > entrySeconds + 0.22 && $0.timeSeconds <= entrySeconds + maxWindowSeconds
        }
        guard !activeMarkers.isEmpty else { return [] }

        let rhythmic = activeMarkers.filter { $0.kind == .beat || $0.kind == .downbeat }
        let peaks = activeMarkers.filter { $0.kind == .peak }

        var chosenSourceTimes: [Double] = []

        switch config.mode {
        case .markersOnly:
            return []

        case .everyNBeats:
            let step = max(1, config.beatStep)
            for (idx, m) in rhythmic.enumerated() where (idx + 1) % step == 0 {
                chosenSourceTimes.append(m.timeSeconds)
            }

        case .peakDrops:
            // Higher sensitivity -> lower strength threshold
            let threshold = Float(max(0.15, 1.05 - config.peakSensitivity))
            let qualifyingPeaks = peaks.filter { $0.strength >= threshold }
            let pool = qualifyingPeaks.isEmpty ? peaks : qualifyingPeaks
            let step = max(1, config.peakStep)
            for (idx, m) in pool.enumerated() where (idx + 1) % step == 0 {
                chosenSourceTimes.append(m.timeSeconds)
            }

        case .progressive:
            // Relaxed every-4-beats in the intro, tightening to every-2-beats once the first major peak hits
            let dropTime = peaks.max(by: { $0.strength < $1.strength })?.timeSeconds ?? (entrySeconds + maxWindowSeconds * 0.45)
            var counterSinceDrop = 0
            for (idx, m) in rhythmic.enumerated() {
                if m.timeSeconds < dropTime - 0.15 {
                    if (idx + 1) % 4 == 0 {
                        chosenSourceTimes.append(m.timeSeconds)
                    }
                } else {
                    counterSinceDrop += 1
                    if counterSinceDrop == 1 || counterSinceDrop % 2 == 0 {
                        chosenSourceTimes.append(m.timeSeconds)
                    }
                }
            }
        }

        // Convert to positive offsets from entrySeconds and deduplicate close cuts
        var offsets: [Double] = []
        var lastOffset: Double = 0
        for srcT in chosenSourceTimes {
            let rel = max(0.25, (srcT - entrySeconds) + offsetSec)
            if rel - lastOffset >= 0.35 {
                offsets.append(rel)
                lastOffset = rel
            }
        }
        return offsets
    }
}

