import Foundation

/// Persists iOS security-scoped bookmarks by stable resource identifier across USB-C reconnects.
@MainActor
public enum MediaBookmarkStore {
    private static let defaultsKey = "com.veyo.mobile.mediaBookmarks"

    public static func save(_ data: Data?, forKey key: String) {
        guard let data else { return }
        var dict = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data] ?? [:]
        dict[key] = data
        UserDefaults.standard.set(dict, forKey: defaultsKey)
    }

    public static func load(forKey key: String) -> Data? {
        let dict = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data]
        return dict?[key]
    }
}

/// RAII handle for in-place USB-C external storage security-scoped URLs and temporary Photos imports.
@MainActor
public final class SecurityScopedMediaResource {
    public let id = UUID()
    public let url: URL
    public let isDirectory: Bool
    public private(set) var bookmarkData: Data?
    private let requiresSecurityScope: Bool
    private var didStartSecurityAccess: Bool
    private let deleteOnRelease: Bool
    private var isReleased = false

    public init(url: URL, requiresSecurityScope: Bool, deleteOnRelease: Bool = false) {
        self.url = url
        self.requiresSecurityScope = requiresSecurityScope
        self.deleteOnRelease = deleteOnRelease
        self.isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if requiresSecurityScope {
            self.didStartSecurityAccess = url.startAccessingSecurityScopedResource()
            self.bookmarkData = Self.makeBookmark(for: url)
        } else {
            self.didStartSecurityAccess = false
            self.bookmarkData = nil
        }
    }

    public func isReachable() -> Bool {
        guard !isReleased else { return false }
        if requiresSecurityScope && !didStartSecurityAccess {
            didStartSecurityAccess = url.startAccessingSecurityScopedResource()
        }
        let reachable = (try? url.checkResourceIsReachable()) == true
        return reachable && FileManager.default.fileExists(atPath: url.path)
    }

    public func refreshBookmark() {
        guard requiresSecurityScope, !isReleased else { return }
        if let updated = Self.makeBookmark(for: url) {
            bookmarkData = updated
        }
    }

    nonisolated public static func makeBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    public static func resolve(bookmarkData: Data) -> SecurityScopedMediaResource? {
        var isStale = false
        guard let resolvedURL = try? URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        let resource = SecurityScopedMediaResource(
            url: resolvedURL,
            requiresSecurityScope: true,
            deleteOnRelease: false
        )
        guard resource.isReachable() else {
            resource.release()
            return nil
        }
        if isStale {
            resource.refreshBookmark()
        }
        return resource
    }

    public func release() {
        guard !isReleased else { return }
        isReleased = true
        if didStartSecurityAccess {
            url.stopAccessingSecurityScopedResource()
        }
        if deleteOnRelease {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
