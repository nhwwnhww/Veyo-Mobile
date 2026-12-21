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
        waveformPeaks: [Float] = []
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
