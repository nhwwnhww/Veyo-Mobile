import Foundation

/// Top-level workspace tab (`Screening` | `Media Bin` | `Develop` | `Workspace` | `Export`).
public enum WorkspaceTab: String, CaseIterable, Identifiable, Sendable {
    case screening
    case mediaBin
    case develop
    case workspace
    case export

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .screening: "Screening"
        case .mediaBin: "Media Bin"
        case .develop: "Develop"
        case .workspace: "Workspace"
        case .export: "Export"
        }
    }
}

/// Filter options for the `Export` workspace tab.
public enum ExportEditFilter: String, CaseIterable, Identifiable, Codable, Sendable {
    case edited
    case all

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .edited: "已修改"
        case .all: "全部"
        }
    }
}

/// Reachability status of an imported clip on internal or external USB-C storage.
public enum MediaAvailability: String, Codable, Equatable, Sendable {
    case available
    case missing
}

/// Availability filter pill options in the Media Bin toolbar.
public enum MediaAvailabilityFilter: String, CaseIterable, Identifiable, Codable, Sendable {
    case all
    case available
    case missing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "全部"
        case .available: "在線"
        case .missing: "離線"
        }
    }
}

/// Sort criterion for Media Bin clips.
public enum MediaSortField: String, CaseIterable, Identifiable, Codable, Sendable {
    case captureDate
    case importedDate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .captureDate: "日期"
        case .importedDate: "新增"
        }
    }
}

/// Star-rating comparison operator (`≥` or `=`).
public enum RatingFilterComparison: String, CaseIterable, Identifiable, Codable, Sendable {
    case atLeast
    case exact

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .atLeast: "≥"
        case .exact: "="
        }
    }

    public func matches(rating: Int, threshold: Int) -> Bool {
        switch self {
        case .atLeast: rating >= threshold
        case .exact: rating == threshold
        }
    }
}

/// Media type filter pill options in the Media Bin toolbar.
public enum MediaTypeFilter: String, CaseIterable, Identifiable, Codable, Sendable {
    case all
    case photo
    case video

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "全部"
        case .photo: "照片"
        case .video: "影片"
        }
    }
}

/// Filter and sort configuration for the Media Bin toolbar.
public struct MediaBinFilterState: Equatable, Codable, Sendable {
    public var mediaTypeFilter: MediaTypeFilter
    public var availabilityFilter: MediaAvailabilityFilter
    public var ratingFilter: Int?
    public var comparison: RatingFilterComparison
    public var sortField: MediaSortField
    public var ascending: Bool

    public init(
        mediaTypeFilter: MediaTypeFilter = .all,
        availabilityFilter: MediaAvailabilityFilter = .all,
        ratingFilter: Int? = nil,
        comparison: RatingFilterComparison = .atLeast,
        sortField: MediaSortField = .captureDate,
        ascending: Bool = false
    ) {
        self.mediaTypeFilter = mediaTypeFilter
        self.availabilityFilter = availabilityFilter
        self.ratingFilter = ratingFilter
        self.comparison = comparison
        self.sortField = sortField
        self.ascending = ascending
    }
}

/// A single imported video or `.CRM` clip entry in the Media Bin.
public struct MediaBinItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var url: URL
    public let filename: String
    public let containerKind: MediaContainerKind
    public let assetType: MediaAssetType
    public let captureDate: Date
    public let importedDate: Date
    public var rating: Int
    public var metadata: VideoClipMetadata?
    public let fileSizeBytes: Int64?
    public let isTemporaryCopy: Bool
    public var scopeRootID: UUID?
    public var availability: MediaAvailability
    public var relativePath: String?
    public var bookmarkData: Data?
    public var folderBookmarkKey: String?
    public var photoLocalIdentifier: String?
    public var photoFormatBadge: String?

    public init(
        id: UUID = UUID(),
        url: URL,
        filename: String? = nil,
        containerKind: MediaContainerKind? = nil,
        assetType: MediaAssetType = .video,
        captureDate: Date = Date(),
        importedDate: Date = Date(),
        rating: Int = 0,
        metadata: VideoClipMetadata? = nil,
        fileSizeBytes: Int64? = nil,
        isTemporaryCopy: Bool = false,
        scopeRootID: UUID? = nil,
        availability: MediaAvailability = .available,
        relativePath: String? = nil,
        bookmarkData: Data? = nil,
        folderBookmarkKey: String? = nil,
        photoLocalIdentifier: String? = nil,
        photoFormatBadge: String? = nil
    ) {
        self.id = id
        self.url = url
        self.filename = filename ?? url.lastPathComponent
        self.containerKind = containerKind ?? (url.pathExtension.lowercased() == "crm" ? .canonCRM : .standardVideo)
        self.assetType = assetType
        self.captureDate = captureDate
        self.importedDate = importedDate
        self.rating = min(max(rating, 0), 5)
        self.metadata = metadata
        self.fileSizeBytes = fileSizeBytes
        self.isTemporaryCopy = isTemporaryCopy
        self.scopeRootID = scopeRootID
        self.availability = availability
        self.relativePath = relativePath
        self.bookmarkData = bookmarkData
        self.folderBookmarkKey = folderBookmarkKey
        self.photoLocalIdentifier = photoLocalIdentifier
        self.photoFormatBadge = photoFormatBadge
    }

    /// Unified edited status across photo and video assets.
    public func isEdited(photoGrade: PhotoGradeSettings?, videoGrade: MobileGradeConfiguration?) -> Bool {
        switch assetType {
        case .photo:
            return photoGrade?.isEdited ?? false
        case .video:
            return videoGrade?.isEdited ?? false
        }
    }
}

public extension Array where Element == MediaBinItem {
    func filteredAndSorted(by filter: MediaBinFilterState) -> [MediaBinItem] {
        let filtered = self.filter { item in
            switch filter.mediaTypeFilter {
            case .all: break
            case .photo: if item.assetType != .photo { return false }
            case .video: if item.assetType != .video { return false }
            }
            switch filter.availabilityFilter {
            case .all: break
            case .available: if item.availability != .available { return false }
            case .missing: if item.availability != .missing { return false }
            }
            if let threshold = filter.ratingFilter {
                return filter.comparison.matches(rating: item.rating, threshold: threshold)
            }
            return true
        }

        return filtered.sorted { lhs, rhs in
            let lDate = (filter.sortField == .captureDate) ? lhs.captureDate : lhs.importedDate
            let rDate = (filter.sortField == .captureDate) ? rhs.captureDate : rhs.importedDate
            if lDate != rDate {
                return filter.ascending ? (lDate < rDate) : (lDate > rDate)
            }
            return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
        }
    }
}
