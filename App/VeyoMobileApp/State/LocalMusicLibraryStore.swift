import AVFoundation
import Foundation
import Observation
import VeyoMobileCore

public enum MusicLinkImportError: LocalizedError, Sendable {
    case invalidURL
    case flowMusicRequiresDownload
    case downloadFailed(String)
    case unsupportedContentType

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "链接格式无效，请粘贴 Google Flow Music、Google Drive 或直链音频网址。"
        case .flowMusicRequiresDownload:
            return "该 Flow Music 链接需要登录或未公开音频流。请在 Flow Music 中点击「… → Download (M4A / MP3)」，再通过系统分享菜单直接发送到微影，或从「本地文件」导入。"
        case .downloadFailed(let detail):
            return "链接下载失败：\(detail)"
        case .unsupportedContentType:
            return "该链接返回的内容不是有效音频文件，请确认分享权限或改用直链/本地导入。"
        }
    }
}

/// Downloads a single music track from a Google Drive file link, direct audio URL, or public Flow Music share page.
public enum WorkspaceMusicLinkImporter {
    public struct ImportedLinkResult: Sendable {
        public let clip: WorkspaceAudioClip
        public let suggestedCategory: String
        public let sourceURLString: String
    }

    public static func importFromLink(
        _ rawInput: String,
        customTitle: String? = nil,
        preferredCategory: String? = nil,
        preferredTimelineDuration: Double? = nil
    ) async throws -> ImportedLinkResult {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MusicLinkImportError.invalidURL
        }

        // Case 1: Google Drive share link or bare file ID
        if let fileID = GoogleDriveURLResolver.extractFileID(from: trimmed),
           let primaryURL = GoogleDriveURLResolver.directDownloadURL(from: fileID) {
            let data = try await GoogleDrivePublicMusicCatalog.fetchDataWithFallback(
                primary: primaryURL,
                fallback: GoogleDriveURLResolver.fallbackDirectDownloadURL(from: fileID)
            )
            try validateAudioPayload(data)
            let ext = inferAudioExtension(from: data, url: primaryURL)
            let title = cleanTitle(customTitle) ?? "Google Drive 音乐"
            let clip = try await persistDownloadedData(
                data,
                fileExtension: ext,
                title: title,
                sourceKind: .googleDrivePublic,
                preferredTimelineDuration: preferredTimelineDuration
            )
            return ImportedLinkResult(
                clip: clip,
                suggestedCategory: cleanCategory(preferredCategory) ?? "未分类",
                sourceURLString: trimmed
            )
        }

        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else {
            throw MusicLinkImportError.invalidURL
        }

        // Case 2: Public Google Flow Music / Producer.ai share page
        if host.contains("flowmusic.app") || host.contains("producer.ai") || host.contains("riffusion.com") {
            let (pageData, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw MusicLinkImportError.flowMusicRequiresDownload
            }
            guard let html = String(data: pageData, encoding: .utf8),
                  let resolvedAudioURL = extractAudioURL(fromHTML: html) else {
                throw MusicLinkImportError.flowMusicRequiresDownload
            }
            let (audioData, audioResp) = try await URLSession.shared.data(from: resolvedAudioURL)
            if let http = audioResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw MusicLinkImportError.flowMusicRequiresDownload
            }
            try validateAudioPayload(audioData)
            let ext = inferAudioExtension(from: audioData, url: resolvedAudioURL)
            let pageTitle = extractTitle(fromHTML: html)
            let title = cleanTitle(customTitle) ?? pageTitle ?? "Flow Music 曲目"
            let clip = try await persistDownloadedData(
                audioData,
                fileExtension: ext,
                title: title,
                sourceKind: .flowMusic,
                preferredTimelineDuration: preferredTimelineDuration
            )
            return ImportedLinkResult(
                clip: clip,
                suggestedCategory: cleanCategory(preferredCategory) ?? "Flow AI",
                sourceURLString: trimmed
            )
        }

        // Case 3: Direct HTTPS audio URL
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MusicLinkImportError.downloadFailed("HTTP \(http.statusCode)")
        }
        try validateAudioPayload(data)
        let ext = inferAudioExtension(from: data, url: url)
        let urlName = url.deletingPathExtension().lastPathComponent
        let title = cleanTitle(customTitle) ?? (urlName.isEmpty ? "网络音频" : urlName)
        let clip = try await persistDownloadedData(
            data,
            fileExtension: ext,
            title: title,
            sourceKind: .localFile,
            preferredTimelineDuration: preferredTimelineDuration
        )
        return ImportedLinkResult(
            clip: clip,
            suggestedCategory: cleanCategory(preferredCategory) ?? "未分类",
            sourceURLString: trimmed
        )
    }

    private static func persistDownloadedData(
        _ data: Data,
        fileExtension: String,
        title: String,
        sourceKind: WorkspaceAudioSourceKind,
        preferredTimelineDuration: Double?
    ) async throws -> WorkspaceAudioClip {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("veyo_link_\(UUID().uuidString).\(fileExtension)")
        try data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        return try await WorkspaceMusicStorage.importLocalAudioFile(
            from: tempURL,
            title: title,
            sourceKind: sourceKind,
            preferredTimelineDuration: preferredTimelineDuration
        )
    }

    private static func validateAudioPayload(_ data: Data) throws {
        guard data.count > 1024 else {
            throw MusicLinkImportError.unsupportedContentType
        }
        if let head = String(data: data.prefix(80), encoding: .utf8)?.lowercased(),
           head.contains("<!doctype html") || head.contains("<html") {
            throw MusicLinkImportError.unsupportedContentType
        }
    }

    private static func inferAudioExtension(from data: Data, url: URL) -> String {
        let urlExt = url.pathExtension.lowercased()
        if ["mp3", "m4a", "wav", "aac", "aiff", "flac"].contains(urlExt) {
            return urlExt
        }
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4 {
            // RIFF....WAVE
            if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
                return "wav"
            }
            // ID3 or MPEG sync word
            if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) ||
                (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
                return "mp3"
            }
            // ftyp (M4A/MP4)
            if bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
                return "m4a"
            }
            // fLaC
            if bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 {
                return "flac"
            }
        }
        return "m4a"
    }

    private static func extractAudioURL(fromHTML html: String) -> URL? {
        let patterns = [
            #"<meta[^>]+property=["']og:audio(?::secure_url)?["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:audio(?::secure_url)?["']"#,
            #"<audio[^>]+src=["']([^"']+)["']"#,
            #"https://[^\s"'<>\\]+\.(?:m4a|mp3|wav)(?:\?[^\s"'<>\\]*)?"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) {
                let captureIdx = match.numberOfRanges > 1 ? 1 : 0
                if let range = Range(match.range(at: captureIdx), in: html) {
                    let raw = String(html[range]).replacingOccurrences(of: "&amp;", with: "&")
                    if let url = URL(string: raw), url.scheme == "https" {
                        return url
                    }
                }
            }
        }
        return nil
    }

    private static func extractTitle(fromHTML html: String) -> String? {
        let patterns = [
            #"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#,
            #"<title>([^<]+)</title>"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: html) {
                let title = String(html[range])
                    .replacingOccurrences(of: " | Flow Music", with: "")
                    .replacingOccurrences(of: " - Flow Music", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { return title }
            }
        }
        return nil
    }

    private static func cleanTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func cleanCategory(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

/// Unified persistent local Music Library store (`Application Support/VeyoMobile/Music/library.json`)
/// with category organization, favorites, storage metrics, and safe cache/unused-file cleanup.
@MainActor
@Observable
public final class LocalMusicLibraryStore {
    public private(set) var items: [LocalMusicLibraryItem] = []
    public private(set) var customCategories: [String] = []
    public private(set) var libraryDiskBytes: Int64 = 0
    public private(set) var cloudCacheDiskBytes: Int64 = 0

    private static var indexFileURL: URL {
        WorkspaceMusicStorage.persistentMusicRoot.appendingPathComponent("library.json")
    }

    public init() {
        loadFromDisk()
        refreshStorageStats()
    }

    public var allCategories: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for cat in LocalMusicLibraryItem.suggestedCategories + customCategories + items.map(\.category) {
            let trimmed = cat.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !seen.contains(trimmed) {
                seen.insert(trimmed)
                result.append(trimmed)
            }
        }
        return result
    }

    public func loadFromDisk() {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: Self.indexFileURL),
           let index = try? decoder.decode(LocalMusicLibraryIndex.self, from: data) {
            // Keep only entries whose audio files still exist on disk
            self.items = index.items
                .filter { fm.fileExists(atPath: WorkspaceMusicStorage.resolveLocalURL(forRelativePath: $0.localRelativePath).path) }
                .sorted { $0.addedAt > $1.addedAt }
            self.customCategories = index.customCategories
        } else {
            self.items = []
            self.customCategories = []
        }
    }

    @discardableResult
    public func register(
        clip: WorkspaceAudioClip,
        category: String? = nil,
        sourceURLString: String? = nil
    ) -> LocalMusicLibraryItem {
        if let existing = items.first(where: { $0.localRelativePath == clip.localRelativePath }) {
            return existing
        }

        let fileURL = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: clip.localRelativePath)
        let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        let resolvedCategory: String = {
            if let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines), !cat.isEmpty {
                return cat
            }
            if clip.sourceKind == .flowMusic {
                return "Flow AI"
            }
            return LocalMusicLibraryItem.defaultCategory
        }()

        let item = LocalMusicLibraryItem(
            title: clip.title,
            artist: clip.artist,
            category: resolvedCategory,
            isFavorite: false,
            sourceKind: clip.sourceKind,
            localRelativePath: clip.localRelativePath,
            remoteCatalogID: clip.remoteCatalogID,
            sourceURLString: sourceURLString,
            durationSeconds: clip.sourceTotalDurationSeconds,
            fileSizeBytes: sizeBytes,
            waveformPeaks: clip.waveformPeaks,
            addedAt: Date()
        )
        items.insert(item, at: 0)
        persistToDisk()
        refreshStorageStats()
        return item
    }

    public func toggleFavorite(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isFavorite.toggle()
        persistToDisk()
    }

    public func updateMetadata(id: UUID, title: String, category: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            items[idx].title = trimmedTitle
        }
        let trimmedCat = category.trimmingCharacters(in: .whitespacesAndNewlines)
        items[idx].category = trimmedCat.isEmpty ? LocalMusicLibraryItem.defaultCategory : trimmedCat
        if !trimmedCat.isEmpty && !LocalMusicLibraryItem.suggestedCategories.contains(trimmedCat) && !customCategories.contains(trimmedCat) {
            customCategories.append(trimmedCat)
        }
        persistToDisk()
    }

    public func addCustomCategory(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !LocalMusicLibraryItem.suggestedCategories.contains(trimmed) && !customCategories.contains(trimmed) {
            customCategories.append(trimmed)
            persistToDisk()
        }
    }

    public func deleteItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        let url = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: removed.localRelativePath)
        try? FileManager.default.removeItem(at: url)
        persistToDisk()
        refreshStorageStats()
    }

    /// Removes all downloaded cloud preview cache files in `Caches/VeyoMusic/` without touching the local library.
    @discardableResult
    public func clearCloudCache() -> Int64 {
        let before = Self.directorySizeBytes(at: WorkspaceMusicStorage.cloudCacheRoot)
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: WorkspaceMusicStorage.cloudCacheRoot, includingPropertiesForKeys: nil) {
            for file in files {
                try? fm.removeItem(at: file)
            }
        }
        refreshStorageStats()
        return before
    }

    /// Safely deletes library items (and orphaned audio files) that are NOT referenced by any project's timeline.
    @discardableResult
    public func cleanupUnusedItems(inUseRelativePaths: Set<String>) -> (removedCount: Int, freedBytes: Int64) {
        let beforeBytes = Self.directorySizeBytes(at: WorkspaceMusicStorage.persistentMusicRoot)
        let fm = FileManager.default
        var removedCount = 0

        let unused = items.filter { !inUseRelativePaths.contains($0.localRelativePath) }
        for item in unused {
            let url = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: item.localRelativePath)
            try? fm.removeItem(at: url)
            removedCount += 1
        }
        items.removeAll { !inUseRelativePaths.contains($0.localRelativePath) }

        // Also sweep orphaned audio files in Music/ not in library index or in-use projects
        let indexedPaths = Set(items.map(\.localRelativePath))
        if let files = try? fm.contentsOfDirectory(at: WorkspaceMusicStorage.persistentMusicRoot, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent != "library.json" {
                let name = file.lastPathComponent
                if !indexedPaths.contains(name) && !inUseRelativePaths.contains(name) {
                    try? fm.removeItem(at: file)
                    removedCount += 1
                }
            }
        }

        persistToDisk()
        refreshStorageStats()
        let afterBytes = Self.directorySizeBytes(at: WorkspaceMusicStorage.persistentMusicRoot)
        return (removedCount, max(0, beforeBytes - afterBytes))
    }

    public func refreshStorageStats() {
        libraryDiskBytes = Self.directorySizeBytes(at: WorkspaceMusicStorage.persistentMusicRoot)
        cloudCacheDiskBytes = Self.directorySizeBytes(at: WorkspaceMusicStorage.cloudCacheRoot)
    }

    public static func formatByteSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    private func persistToDisk() {
        let index = LocalMusicLibraryIndex(
            version: 1,
            items: items,
            customCategories: customCategories
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(index) {
            try? data.write(to: Self.indexFileURL, options: .atomic)
        }
    }

    private static func directorySizeBytes(at dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for file in files {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
