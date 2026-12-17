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
        let playhead = try container.decodeIfPresent(Double.self, forKey: .lastPlayheadSeconds) ?? 0
        self.lastPlayheadSeconds = max(0, playhead)
        self.cachedDurationSeconds = try container.decodeIfPresent(Double.self, forKey: .cachedDurationSeconds)
        self.cachedSpecBadge = try container.decodeIfPresent(String.self, forKey: .cachedSpecBadge)
    }

    public var isEdited: Bool {
        assetType == .photo ? (photoGrade?.isEdited ?? false) : grade.isEdited
    }
}

/// Pure-index project file referencing external USB-C / Files / Photos media with zero file duplication.
public struct VeyoProject: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public let createdAt: Date
    public var updatedAt: Date
    public var folderBookmarks: [String: Data]
    public var entries: [ProjectMediaEntry]
    public var coverEntryID: UUID?

    public init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        folderBookmarks: [String: Data] = [:],
        entries: [ProjectMediaEntry] = [],
        coverEntryID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.folderBookmarks = folderBookmarks
        self.entries = entries
        self.coverEntryID = coverEntryID
    }

    /// Trims leading/trailing whitespace and returns `nil` when blank (enforcing mandatory naming).
    public static func validatedName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
