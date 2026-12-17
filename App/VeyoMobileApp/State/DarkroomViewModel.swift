@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import Foundation
import Observation
import Photos
import PhotosUI
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VeyoMobileCore
import VeyoPhotoEngine
import VeyoVideoEngine

/// Active `.CRM` companion state presented when a Canon Cinema RAW Light file is opened.
public struct CRMClipStatus: Equatable {
    public let crmURL: URL
    public let metadata: VideoClipMetadata
    public let containerInfo: CRMContainerInfo
    public let companionProxyURL: URL?
    public let isNativeBackendAvailable: Bool
    public var activeProxyFilename: String?
}

private struct SendableAVAssetBox: @unchecked Sendable {
    let asset: AVAsset?
}

private struct SendableUIImageBox: @unchecked Sendable {
    let image: UIImage?
}

private struct SendableCGImageBox: @unchecked Sendable {
    let image: CGImage?
}

private struct SendableImageDataBox: @unchecked Sendable {
    let data: Data?
    let uti: String?
}

private struct SendableCIImageBox: @unchecked Sendable {
    let image: CIImage?
}

private struct SendableMaskSetBox: @unchecked Sendable {
    let masks: [PhotoMaskKind: CIImage]
    let overlay: CIImage?
}

/// Central `@MainActor` coordinator for Mandatory-Named Zero-Copy Projects, Media Bin & Develop.
@MainActor
@Observable
public final class DarkroomViewModel {
    public var renderer: MobileVideoMetalRenderer?
    public let photoEngine: PhotoEngine
    public var engineStartupError: String?

    // Project workflow state
    public var projects: [VeyoProject] = []
    public var activeProject: VeyoProject?
    public var projectCoverThumbnails: [UUID: UIImage] = [:]

    // Navigation & Media Bin state
    public var activeTab: WorkspaceTab = .mediaBin
    public var mediaItems: [MediaBinItem] = []
    public var thumbnails: [UUID: UIImage] = [:]
    public var filterState: MediaBinFilterState = .init()
    public var selectedClipID: UUID?
    public var isScanningFolder: Bool = false

    // Offline & Relink state
    public var activeClipAvailability: MediaAvailability = .available
    public var activeOfflineReason: String?
    public var toastMessage: String?

    // Develop state (Video + Photo)
    public var activeAssetType: MediaAssetType = .video
    public var metadata: VideoClipMetadata?
    public var crmStatus: CRMClipStatus?
    public var activeSourceURL: URL?

    public var grade: MobileGradeConfiguration = .default
    public var selectedParameter: GradeParameter = .exposure
    public var isBeforeAfterHeld: Bool = false

    // Photo Develop state
    public var photoGrade: PhotoGradeSettings = .default
    public var selectedPhotoParameter: PhotoGradeParameter = .exposure
    public var isCroppingPhoto: Bool = false
    public var isEditingPhotoMasks: Bool = false
    public var selectedMaskID: UUID?
    public var isMaskOverlayVisible: Bool = false
    public var isGeneratingMask: Bool = false
    public var activePhotoProxy: PhotoProxyPayload?
    public var activePhotoPreviewImage: UIImage?
    public var activePhotoSpecText: String?

    public var isFullscreenPreviewPresented: Bool = false
    public var isDevelopDrawerExpanded: Bool = true
    private var isNavigatingMedia: Bool = false

    public var isPlaying: Bool = false
    public var durationSeconds: Double = 0
    public var currentTimeSeconds: Double = 0
    public var isScrubbing: Bool = false

    public var isImporting: Bool = false
    public var importErrorMessage: String?

    public var isShowingExportSheet: Bool = false
    public var exportPreset: ExportPreset = .default
    public var isExporting: Bool = false
    public var exportProgress: ExportProgress?
    public var exportedFileURL: URL?
    public var exportErrorMessage: String?
    public var savedToPhotosSuccess: Bool = false

    // Photo Export state
    public var isShowingPhotoExportSheet: Bool = false
    public var photoExportFormat: PhotoExportFormat = .jpeg
    public var exportedPhotoURL: URL?
    public var exportedPhotoDimensions: String?
    public var exportedPhotoSizeBytes: Int64 = 0
    public var photoExportUsedPreviewFallback: Bool = false

    private var activeDecoder: (any VideoFrameDecoder)?
    private var activePhotoAsset: AVAsset?
    private var retainedResources: [UUID: SecurityScopedMediaResource] = [:]
    private var folderBookmarksByKey: [String: Data] = [:]
    private var scopeRootKeyByID: [UUID: String] = [:]
    private var proxyResource: SecurityScopedMediaResource?
    private var gradesByClipID: [UUID: MobileGradeConfiguration] = [:]
    private var photoGradesByClipID: [UUID: PhotoGradeSettings] = [:]
    private var photoSpecByClipID: [UUID: String] = [:]
    private var activePhotoSourceData: Data?
    private var activePhotoFileExtension: String = ""
    @ObservationIgnored private var activeMaskImages: [PhotoMaskKind: CIImage] = [:]
    @ObservationIgnored private var maskOverlayHideTask: Task<Void, Never>?
    private var photoRenderGeneration: Int = 0
    private var savedResumeTimeByClipID: [UUID: Double] = [:]
    private var displayLink: CADisplayLink?
    private var exportTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var reachabilityPollingTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    public init() {
        var createdRenderer: MobileVideoMetalRenderer?
        do {
            createdRenderer = try MobileVideoMetalRenderer()
            self.renderer = createdRenderer
        } catch {
            self.engineStartupError = error.localizedDescription
        }
        self.photoEngine = PhotoEngine(device: createdRenderer?.device)
        refreshProjectsList()
    }

    public var hasPlayableVideo: Bool {
        activeDecoder?.canPlayFrames == true && activeClipAvailability == .available
    }

    public var canExport: Bool {
        guard activeClipAvailability == .available && !isExporting else { return false }
        if activeAssetType == .photo {
            return activePhotoProxy != nil && (activeSourceURL != nil || activePhotoSourceData != nil)
        }
        return hasPlayableVideo && (activeSourceURL != nil || activePhotoAsset != nil)
    }

    public var missingItemCount: Int {
        mediaItems.filter { $0.availability == .missing }.count
    }

    public var filteredAndSortedItems: [MediaBinItem] {
        mediaItems.filteredAndSorted(by: filterState)
    }

    public var currentMediaIndexInBin: Int? {
        guard let selectedClipID else { return nil }
        return filteredAndSortedItems.firstIndex(where: { $0.id == selectedClipID })
    }

    public var currentMediaPositionText: String? {
        let items = filteredAndSortedItems
        guard !items.isEmpty, let index = currentMediaIndexInBin else { return nil }
        return "\(index + 1) / \(items.count)"
    }

    public var selectedMediaItem: MediaBinItem? {
        guard let selectedClipID else { return nil }
        return mediaItems.first(where: { $0.id == selectedClipID })
    }

    public var activeItemRating: Int {
        selectedMediaItem?.rating ?? 0
    }

    public var selectedMaskLayer: PhotoMaskLayer? {
        guard let selectedMaskID else { return nil }
        return photoGrade.masks.first(where: { $0.id == selectedMaskID })
    }

    // MARK: - Project Management

    public func refreshProjectsList() {
        projects = ProjectStore.loadProjects()
        var covers: [UUID: UIImage] = [:]
        for project in projects {
            if let img = ProjectStore.loadCoverThumbnail(for: project) {
                covers[project.id] = img
            }
        }
        projectCoverThumbnails = covers
    }

    public func createAndOpenProject(name: String) {
        guard let created = ProjectStore.createProject(name: name) else { return }
        refreshProjectsList()
        openProject(created)
    }

    public func renameProject(id: UUID, newName: String) {
        guard let updated = ProjectStore.renameProject(id: id, newName: newName) else { return }
        if activeProject?.id == id {
            activeProject = updated
        }
        refreshProjectsList()
    }

    public func deleteProject(id: UUID) {
        if activeProject?.id == id {
            closeActiveProject(saveFirst: false)
        }
        ProjectStore.deleteProject(id: id)
        refreshProjectsList()
    }

    public func openProject(_ project: VeyoProject) {
        if activeProject != nil {
            closeActiveProject(saveFirst: true)
        }

        var loadedProject = project
        loadedProject.updatedAt = Date()
        ProjectStore.saveProject(loadedProject)

        activeProject = loadedProject
        activeTab = .mediaBin
        filterState = .init()
        folderBookmarksByKey = loadedProject.folderBookmarks

        var restoredItems: [MediaBinItem] = []
        var restoredThumbs: [UUID: UIImage] = [:]
        gradesByClipID = [:]
        photoGradesByClipID = [:]
        photoSpecByClipID = [:]
        savedResumeTimeByClipID = [:]

        for entry in loadedProject.entries {
            gradesByClipID[entry.id] = entry.grade
            if let pGrade = entry.photoGrade {
                photoGradesByClipID[entry.id] = pGrade
            }
            if let cachedSpec = entry.cachedSpecBadge {
                photoSpecByClipID[entry.id] = cachedSpec
            }
            savedResumeTimeByClipID[entry.id] = entry.lastPlayheadSeconds
            if let cachedThumb = ProjectStore.loadThumbnail(projectID: loadedProject.id, entryID: entry.id) {
                restoredThumbs[entry.id] = cachedThumb
            }

            switch entry.source {
            case .fileBookmark(let bookmarkData, let originalPath, let filename, let relativePath, let fileSizeBytes, let folderBookmarkKey):
                let url = URL(fileURLWithPath: originalPath)
                let isTempCopy = originalPath.hasPrefix(FileManager.default.temporaryDirectory.path)
                let formatBadge = entry.assetType == .photo
                    ? PhotoSupportedFormats.formatBadge(forFileExtension: url.pathExtension)
                    : nil
                restoredItems.append(MediaBinItem(
                    id: entry.id,
                    url: url,
                    filename: filename,
                    containerKind: url.pathExtension.lowercased() == "crm" ? .canonCRM : .standardVideo,
                    assetType: entry.assetType,
                    captureDate: entry.captureDate,
                    importedDate: entry.importedDate,
                    rating: entry.rating,
                    metadata: nil,
                    fileSizeBytes: fileSizeBytes,
                    isTemporaryCopy: isTempCopy,
                    scopeRootID: nil,
                    availability: .available,
                    relativePath: relativePath,
                    bookmarkData: bookmarkData,
                    folderBookmarkKey: folderBookmarkKey,
                    photoLocalIdentifier: nil,
                    photoFormatBadge: formatBadge
                ))

            case .photoLibrary(let localIdentifier, let filename):
                let virtualURL = URL(fileURLWithPath: "/photos/\(localIdentifier)/\(filename)")
                let formatBadge = entry.assetType == .photo
                    ? PhotoSupportedFormats.formatBadge(forFileExtension: (filename as NSString).pathExtension)
                    : nil
                restoredItems.append(MediaBinItem(
                    id: entry.id,
                    url: virtualURL,
                    filename: filename,
                    containerKind: .standardVideo,
                    assetType: entry.assetType,
                    captureDate: entry.captureDate,
                    importedDate: entry.importedDate,
                    rating: entry.rating,
                    metadata: nil,
                    fileSizeBytes: nil,
                    isTemporaryCopy: false,
                    scopeRootID: nil,
                    availability: .available,
                    relativePath: nil,
                    bookmarkData: nil,
                    folderBookmarkKey: nil,
                    photoLocalIdentifier: localIdentifier,
                    photoFormatBadge: formatBadge
                ))
            }
        }

        mediaItems = restoredItems
        thumbnails = restoredThumbs

        Task {
            await checkMediaAvailability(attemptAutoReconnect: true)
            enqueueMetadataAndThumbnails(for: mediaItems.map(\.id))
        }
    }

    public func closeActiveProject(saveFirst: Bool = true) {
        if isFullscreenPreviewPresented {
            exitFullscreenPreview()
        }
        if saveFirst {
            persistActiveProject()
        }

        stopPlaybackLoop()
        reachabilityPollingTask?.cancel()
        reachabilityPollingTask = nil
        probeTask?.cancel()
        probeTask = nil
        exportTask?.cancel()
        exportTask = nil

        activeDecoder?.close()
        activeDecoder = nil
        activePhotoAsset = nil
        renderer?.clearFrameAndFlushCache()

        proxyResource?.release()
        proxyResource = nil
        for (_, res) in retainedResources {
            res.release()
        }
        retainedResources.removeAll()
        folderBookmarksByKey.removeAll()
        scopeRootKeyByID.removeAll()

        mediaItems.removeAll()
        thumbnails.removeAll()
        gradesByClipID.removeAll()
        photoGradesByClipID.removeAll()
        photoSpecByClipID.removeAll()
        savedResumeTimeByClipID.removeAll()

        selectedClipID = nil
        activeAssetType = .video
        metadata = nil
        crmStatus = nil
        activeSourceURL = nil
        isPlaying = false
        currentTimeSeconds = 0
        durationSeconds = 0
        activeClipAvailability = .available
        activeOfflineReason = nil
        grade = .default
        photoGrade = .default
        activePhotoProxy = nil
        activePhotoPreviewImage = nil
        activePhotoSpecText = nil
        activePhotoSourceData = nil
        activePhotoFileExtension = ""
        isCroppingPhoto = false
        isEditingPhotoMasks = false
        selectedMaskID = nil
        isMaskOverlayVisible = false
        isGeneratingMask = false
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        activeMaskImages.removeAll()
        photoEngine.removeAllCachedMasks()
        isShowingPhotoExportSheet = false
        if let oldPhotoExport = exportedPhotoURL {
            try? FileManager.default.removeItem(at: oldPhotoExport)
            exportedPhotoURL = nil
        }
        activeProject = nil

        refreshProjectsList()
    }

    public func persistActiveProject() {
        guard var project = activeProject else { return }

        var entries: [ProjectMediaEntry] = []
        entries.reserveCapacity(mediaItems.count)

        for item in mediaItems {
            let source: MediaSourceReference
            if let localID = item.photoLocalIdentifier {
                source = .photoLibrary(localIdentifier: localID, filename: item.filename)
            } else {
                source = .fileBookmark(
                    bookmarkData: item.bookmarkData,
                    originalPath: item.url.path,
                    filename: item.filename,
                    relativePath: item.relativePath,
                    fileSizeBytes: item.fileSizeBytes,
                    folderBookmarkKey: item.folderBookmarkKey
                )
            }

            let entryGrade = (item.id == selectedClipID && item.assetType == .video)
                ? grade
                : (gradesByClipID[item.id] ?? .default)
            let entryPhotoGrade: PhotoGradeSettings? = (item.assetType == .photo)
                ? ((item.id == selectedClipID) ? photoGrade : (photoGradesByClipID[item.id] ?? .default))
                : nil
            let resumeSec = (item.id == selectedClipID && activeClipAvailability == .available && item.assetType == .video)
                ? currentTimeSeconds
                : (savedResumeTimeByClipID[item.id] ?? 0)
            let cachedBadge = (item.assetType == .photo)
                ? (photoSpecByClipID[item.id] ?? item.photoFormatBadge)
                : item.metadata?.compactBadgeText

            entries.append(ProjectMediaEntry(
                id: item.id,
                assetType: item.assetType,
                source: source,
                captureDate: item.captureDate,
                importedDate: item.importedDate,
                rating: item.rating,
                grade: entryGrade,
                photoGrade: entryPhotoGrade,
                lastPlayheadSeconds: resumeSec,
                cachedDurationSeconds: item.metadata?.durationSeconds,
                cachedSpecBadge: cachedBadge
            ))
        }

        project.entries = entries
        project.folderBookmarks = folderBookmarksByKey
        if project.coverEntryID == nil || !entries.contains(where: { $0.id == project.coverEntryID }) {
            project.coverEntryID = entries.first?.id
        }
        project.updatedAt = Date()
        activeProject = project
        ProjectStore.saveProject(project)
    }

    public func switchTab(to tab: WorkspaceTab) {
        guard activeTab != tab else { return }
        if tab == .mediaBin {
            if isFullscreenPreviewPresented {
                exitFullscreenPreview()
            }
            if isPlaying {
                pause()
            }
        }
        activeTab = tab
        if tab == .develop {
            Task {
                await checkMediaAvailability(attemptAutoReconnect: true)
            }
        }
    }

    public func navigateRelative(offset: Int) {
        guard !isNavigatingMedia, offset != 0 else { return }
        let items = filteredAndSortedItems
        guard let currentIndex = currentMediaIndexInBin else { return }
        let targetIndex = currentIndex + offset
        guard items.indices.contains(targetIndex) else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let targetItem = items[targetIndex]
        isNavigatingMedia = true
        Task {
            defer { isNavigatingMedia = false }
            await selectAndDevelop(item: targetItem)
        }
    }

    public func enterFullscreenPreview() {
        guard activeTab == .develop, activeClipAvailability == .available else { return }
        if activeAssetType == .photo {
            guard activePhotoProxy != nil else { return }
            if isCroppingPhoto {
                togglePhotoCropMode(false)
            }
        } else {
            guard hasPlayableVideo else { return }
        }
        if isBeforeAfterHeld {
            setBeforeAfterHeld(false)
        }
        if isMaskOverlayVisible {
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
            isMaskOverlayVisible = false
            if activeAssetType == .photo {
                refreshPhotoPreview()
            }
        }
        isFullscreenPreviewPresented = true
        OrientationManager.shared.setAllowLandscape(true)
    }

    public func exitFullscreenPreview() {
        guard isFullscreenPreviewPresented || OrientationManager.shared.allowedOrientations != .portrait else {
            isFullscreenPreviewPresented = false
            return
        }
        isFullscreenPreviewPresented = false
        OrientationManager.shared.setAllowLandscape(false)
    }

    // MARK: - Media Bin Rating & Sorting

    public func setRating(_ rating: Int, for itemID: UUID) {
        let clamped = min(max(rating, 0), 5)
        if let idx = mediaItems.firstIndex(where: { $0.id == itemID }) {
            mediaItems[idx].rating = clamped
            persistActiveProject()
        }
    }

    public func setActiveItemRating(_ rating: Int) {
        guard let id = selectedClipID else { return }
        setRating(rating, for: id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func setDevelopDrawerExpanded(_ expanded: Bool) {
        isDevelopDrawerExpanded = expanded
        if !expanded && isCroppingPhoto {
            togglePhotoCropMode(false)
        }
    }

    public func setRating(_ rating: Int, for itemIDs: Set<UUID>) {
        guard !itemIDs.isEmpty else { return }
        let clamped = min(max(rating, 0), 5)
        var updatedCount = 0
        for idx in mediaItems.indices where itemIDs.contains(mediaItems[idx].id) {
            mediaItems[idx].rating = clamped
            updatedCount += 1
        }
        guard updatedCount > 0 else { return }
        persistActiveProject()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if clamped == 0 {
            showToast("已清除 \(updatedCount) 项评分")
        } else {
            showToast("已将 \(updatedCount) 项设为 \(clamped) 星")
        }
    }

    public func refreshMediaBinAvailability() async {
        guard activeProject != nil else { return }
        let previouslyMissingIDs = Set(mediaItems.filter { $0.availability == .missing }.map(\.id))

        await checkMediaAvailability(attemptAutoReconnect: true)

        let recoveredIDs = mediaItems
            .filter { previouslyMissingIDs.contains($0.id) && $0.availability == .available }
            .map(\.id)
        let missingThumbIDs = mediaItems
            .filter { $0.availability == .available && thumbnails[$0.id] == nil }
            .map(\.id)
        let idsToProbe = Array(Set(recoveredIDs).union(missingThumbIDs))
        if !idsToProbe.isEmpty {
            enqueueMetadataAndThumbnails(for: idsToProbe)
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !recoveredIDs.isEmpty {
            showToast("已恢复 \(recoveredIDs.count) 个在线素材")
        } else if missingItemCount == 0 {
            showToast("全部素材均在线")
        } else {
            showToast("仍有 \(missingItemCount) 个素材离线，请检查读卡器连接")
        }
    }

    public func removeItemsFromProject(ids: Set<UUID>, deleteOriginalFiles: Bool) async {
        guard let projectID = activeProject?.id, !ids.isEmpty else { return }
        let targets = mediaItems.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }

        var removedIDs: Set<UUID> = []
        var deletedCount = 0
        var failedCount = 0

        if !deleteOriginalFiles {
            removedIDs = Set(targets.map(\.id))
        } else {
            // 1. Files / USB-C items
            for item in targets where item.photoLocalIdentifier == nil {
                if removeDiskFileSafely(for: item) {
                    deletedCount += 1
                    removedIDs.insert(item.id)
                } else {
                    failedCount += 1
                }
            }

            // 2. Photos Library items
            let photoTargets = targets.filter { $0.photoLocalIdentifier != nil }
            var existingMap: [String: UUID] = [:]
            for item in photoTargets {
                guard let localID = item.photoLocalIdentifier else { continue }
                if PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).count > 0 {
                    existingMap[localID] = item.id
                } else {
                    removedIDs.insert(item.id)
                }
            }

            if !existingMap.isEmpty {
                let authStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                if authStatus == .authorized || authStatus == .limited {
                    let localIDs = Array(existingMap.keys)
                    do {
                        try await PHPhotoLibrary.shared().performChanges {
                            let assets = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: nil)
                            if assets.count > 0 {
                                PHAssetChangeRequest.deleteAssets(assets)
                            }
                        }
                        deletedCount += existingMap.count
                        removedIDs.formUnion(existingMap.values)
                    } catch {
                        failedCount += existingMap.count
                    }
                } else {
                    failedCount += existingMap.count
                }
            }
        }

        if !removedIDs.isEmpty {
            if let activeID = selectedClipID, removedIDs.contains(activeID) {
                clearActiveSelectionAfterDeletion()
            }

            for id in removedIDs {
                ProjectStore.deleteThumbnail(projectID: projectID, entryID: id)
                thumbnails.removeValue(forKey: id)
                gradesByClipID.removeValue(forKey: id)
                photoGradesByClipID.removeValue(forKey: id)
                photoSpecByClipID.removeValue(forKey: id)
                savedResumeTimeByClipID.removeValue(forKey: id)
            }
            mediaItems.removeAll { removedIDs.contains($0.id) }
            persistActiveProject()
            updatePollingState()
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !deleteOriginalFiles {
            showToast("已从项目移除 \(removedIDs.count) 项（保留原档）")
        } else if failedCount == 0 {
            showToast("已删除 \(deletedCount) 个原始文件并移出项目")
        } else {
            showToast("成功删除 \(deletedCount) 项，\(failedCount) 项无法删除")
        }
    }

    private func removeDiskFileSafely(for item: MediaBinItem) -> Bool {
        if item.isTemporaryCopy {
            do {
                if FileManager.default.fileExists(atPath: item.url.path) {
                    try FileManager.default.removeItem(at: item.url)
                }
                return true
            } catch {
                return false
            }
        }

        var candidateURL = item.url
        var tempScopeResource: SecurityScopedMediaResource?
        defer { tempScopeResource?.release() }

        if let scopeID = item.scopeRootID,
           let scope = retainedResources[scopeID],
           scope.isReachable() {
            // Active folder/file scope is already retained.
        } else if let fileBookmark = item.bookmarkData ?? MediaBookmarkStore.load(forKey: "file_\(item.filename)"),
                  let resolvedFile = SecurityScopedMediaResource.resolve(bookmarkData: fileBookmark) {
            tempScopeResource = resolvedFile
            candidateURL = resolvedFile.url
        } else if let folderKey = item.folderBookmarkKey,
                  let folderBookmark = folderBookmarksByKey[folderKey],
                  let resolvedFolder = SecurityScopedMediaResource.resolve(bookmarkData: folderBookmark) {
            tempScopeResource = resolvedFolder
            if resolvedFolder.isDirectory, let rel = item.relativePath {
                candidateURL = resolvedFolder.url.appendingPathComponent(rel)
            }
        }

        let didStartDirectScope = candidateURL.startAccessingSecurityScopedResource()
        defer {
            if didStartDirectScope {
                candidateURL.stopAccessingSecurityScopedResource()
            }
        }

        guard FileManager.default.fileExists(atPath: candidateURL.path) else {
            return false
        }

        do {
            try FileManager.default.removeItem(at: candidateURL)
            return true
        } catch {
            return false
        }
    }

    private func clearActiveSelectionAfterDeletion() {
        stopPlaybackLoop()
        activeDecoder?.close()
        activeDecoder = nil
        activePhotoAsset = nil
        renderer?.clearFrameAndFlushCache()
        proxyResource?.release()
        proxyResource = nil

        selectedClipID = nil
        metadata = nil
        crmStatus = nil
        activeSourceURL = nil
        isPlaying = false
        currentTimeSeconds = 0
        durationSeconds = 0
        activeClipAvailability = .available
        activeOfflineReason = nil
        grade = .default
        photoGrade = .default
        activePhotoProxy = nil
        activePhotoPreviewImage = nil
        activePhotoSpecText = nil
        activePhotoSourceData = nil
        activePhotoFileExtension = ""
        isCroppingPhoto = false
        isEditingPhotoMasks = false
        selectedMaskID = nil
        isMaskOverlayVisible = false
        isGeneratingMask = false
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        activeMaskImages.removeAll()
    }

    public func toggleRatingFilter(_ stars: Int) {
        if filterState.ratingFilter == stars {
            filterState.ratingFilter = nil
        } else {
            filterState.ratingFilter = stars
        }
    }

    public func toggleFilterComparison() {
        filterState.comparison = (filterState.comparison == .atLeast) ? .exact : .atLeast
    }

    public func toggleSortDirection() {
        filterState.ascending.toggle()
    }

    // MARK: - Zero-Copy Importing (Files / USB-C Folders & PHAsset localIdentifier)

    public func importFromFilePicker(urls: [URL]) {
        guard activeProject != nil, !urls.isEmpty else { return }
        isScanningFolder = true
        importErrorMessage = nil

        var newResources: [(resource: SecurityScopedMediaResource, folderKey: String?)] = []
        for url in urls {
            let resource = SecurityScopedMediaResource(url: url, requiresSecurityScope: true, deleteOnRelease: false)
            retainedResources[resource.id] = resource
            var folderKey: String?
            if resource.isDirectory, let bookmark = resource.bookmarkData {
                let key = "folder_\(url.lastPathComponent)_\(resource.id.uuidString.prefix(8))"
                folderBookmarksByKey[key] = bookmark
                scopeRootKeyByID[resource.id] = key
                folderKey = key
            } else if let bookmark = resource.bookmarkData {
                MediaBookmarkStore.save(bookmark, forKey: "file_\(url.lastPathComponent)")
            }
            newResources.append((resource, folderKey))
        }

        let isSingleDirectFile: Bool = {
            guard urls.count == 1, let first = urls.first else { return false }
            let isDir = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return !isDir
        }()

        Task {
            defer { isScanningFolder = false }

            var addedItems: [MediaBinItem] = []
            for entry in newResources {
                let resource = entry.resource
                let scanned = MediaBinScanner.scan(urls: [resource.url])
                if scanned.isEmpty {
                    if let key = entry.folderKey {
                        folderBookmarksByKey.removeValue(forKey: key)
                    }
                    scopeRootKeyByID.removeValue(forKey: resource.id)
                    retainedResources.removeValue(forKey: resource.id)?.release()
                    continue
                }
                for file in scanned {
                    let path = file.url.standardizedFileURL.path
                    if let existingIdx = mediaItems.firstIndex(where: { $0.url.standardizedFileURL.path == path }) {
                        mediaItems[existingIdx].availability = .available
                        mediaItems[existingIdx].scopeRootID = resource.id
                        mediaItems[existingIdx].folderBookmarkKey = entry.folderKey ?? mediaItems[existingIdx].folderBookmarkKey
                        if addedItems.isEmpty && isSingleDirectFile {
                            addedItems.append(mediaItems[existingIdx])
                        }
                        continue
                    }
                    let fileBookmark = SecurityScopedMediaResource.makeBookmark(for: file.url) ?? resource.bookmarkData
                    let formatBadge = file.assetType == .photo
                        ? PhotoSupportedFormats.formatBadge(forFileExtension: file.url.pathExtension)
                        : nil
                    let item = MediaBinItem(
                        url: file.url,
                        filename: file.url.lastPathComponent,
                        containerKind: file.containerKind,
                        assetType: file.assetType,
                        captureDate: file.captureDate,
                        importedDate: Date(),
                        rating: 0,
                        metadata: nil,
                        fileSizeBytes: file.fileSizeBytes,
                        isTemporaryCopy: false,
                        scopeRootID: resource.id,
                        availability: .available,
                        relativePath: file.relativePath,
                        bookmarkData: fileBookmark,
                        folderBookmarkKey: entry.folderKey,
                        photoLocalIdentifier: nil,
                        photoFormatBadge: formatBadge
                    )
                    mediaItems.append(item)
                    addedItems.append(item)
                }
            }

            guard !addedItems.isEmpty else {
                importErrorMessage = "未在所选文件或文件夹中找到支持的视频或照片。"
                return
            }

            persistActiveProject()
            enqueueMetadataAndThumbnails(for: addedItems.map(\.id))

            if isSingleDirectFile, let firstItem = addedItems.first {
                await selectAndDevelop(item: firstItem)
            } else {
                activeTab = .mediaBin
            }
        }
    }

    /// Zero-copy Photos import: persists only `PHAsset.localIdentifier` in the project index.
    public func importFromPhotosItems(_ items: [PhotosPickerItem]) {
        guard activeProject != nil, !items.isEmpty else { return }
        isImporting = true
        importErrorMessage = nil

        Task {
            defer { isImporting = false }

            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status == .authorized || status == .limited else {
                importErrorMessage = "需要系统相册访问权限以零拷贝关联相册视频（不会复制原文件）。"
                return
            }

            let identifiers = items.compactMap(\.itemIdentifier)
            guard !identifiers.isEmpty else {
                importErrorMessage = "未能获取所选相册项目的唯一标识符，请确认已授予相册权限。"
                return
            }

            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
            var fetchedAssets: [PHAsset] = []
            fetchResult.enumerateObjects { asset, _, _ in
                if asset.mediaType == .video || asset.mediaType == .image {
                    fetchedAssets.append(asset)
                }
            }

            guard !fetchedAssets.isEmpty else {
                importErrorMessage = "所选相册项目中未包含可编辑的照片或视频。"
                return
            }

            var addedIDs: [UUID] = []
            for phAsset in fetchedAssets {
                if let existingIdx = mediaItems.firstIndex(where: { $0.photoLocalIdentifier == phAsset.localIdentifier }) {
                    mediaItems[existingIdx].availability = .available
                    addedIDs.append(mediaItems[existingIdx].id)
                    continue
                }
                let isPhoto = phAsset.mediaType == .image
                let resources = PHAssetResource.assetResources(for: phAsset)
                let primaryResource: PHAssetResource? = isPhoto
                    ? (resources.first(where: { $0.type == .fullSizePhoto || $0.type == .photo }) ?? resources.first)
                    : (resources.first(where: { $0.type == .video }) ?? resources.first)
                let defaultExt = isPhoto ? "HEIC" : "MOV"
                let filename = primaryResource?.originalFilename ?? "IMG_\(phAsset.localIdentifier.prefix(8)).\(defaultExt)"
                let fileSize = (primaryResource?.value(forKey: "fileSize") as? NSNumber)?.int64Value
                let virtualURL = URL(fileURLWithPath: "/photos/\(phAsset.localIdentifier)/\(filename)")
                let formatBadge = isPhoto
                    ? PhotoSupportedFormats.formatBadge(forFileExtension: (filename as NSString).pathExtension)
                    : nil

                let item = MediaBinItem(
                    url: virtualURL,
                    filename: filename,
                    containerKind: .standardVideo,
                    assetType: isPhoto ? .photo : .video,
                    captureDate: phAsset.creationDate ?? Date(),
                    importedDate: Date(),
                    rating: 0,
                    metadata: nil,
                    fileSizeBytes: fileSize,
                    isTemporaryCopy: false,
                    scopeRootID: nil,
                    availability: .available,
                    relativePath: nil,
                    bookmarkData: nil,
                    folderBookmarkKey: nil,
                    photoLocalIdentifier: phAsset.localIdentifier,
                    photoFormatBadge: formatBadge
                )
                mediaItems.append(item)
                addedIDs.append(item.id)
            }

            persistActiveProject()
            enqueueMetadataAndThumbnails(for: addedIDs)

            if addedIDs.count == 1,
               let onlyID = addedIDs.first,
               let onlyItem = mediaItems.first(where: { $0.id == onlyID }) {
                await selectAndDevelop(item: onlyItem)
            } else {
                activeTab = .mediaBin
            }
        }
    }

    public func importCompanionProxyFromFilePicker(url: URL) {
        let resource = SecurityScopedMediaResource(url: url, requiresSecurityScope: true, deleteOnRelease: false)
        Task {
            await openImportedMedia(
                url: resource.url,
                companionResource: resource,
                clipID: selectedClipID,
                isCompanionProxyForCurrentCRM: true
            )
        }
    }

    public func loadDetectedCompanionProxy(_ proxyURL: URL) {
        let resource = SecurityScopedMediaResource(url: proxyURL, requiresSecurityScope: true, deleteOnRelease: false)
        Task {
            await openImportedMedia(
                url: resource.url,
                companionResource: resource,
                clipID: selectedClipID,
                isCompanionProxyForCurrentCRM: true
            )
        }
    }

    public func selectAndDevelop(item: MediaBinItem) async {
        if let currentID = selectedClipID {
            if activeAssetType == .photo {
                photoGradesByClipID[currentID] = photoGrade
            } else {
                gradesByClipID[currentID] = grade
                if activeClipAvailability == .available {
                    savedResumeTimeByClipID[currentID] = currentTimeSeconds
                }
            }
            persistActiveProject()
        }
        selectedClipID = item.id
        activeAssetType = item.assetType
        isCroppingPhoto = false
        isEditingPhotoMasks = false
        isMaskOverlayVisible = false
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        activeTab = .develop

        await checkMediaAvailability(attemptAutoReconnect: true)
        let latestItem = mediaItems.first(where: { $0.id == item.id }) ?? item
        if latestItem.availability == .missing {
            stopPlaybackLoop()
            activeDecoder?.close()
            activeDecoder = nil
            activePhotoAsset = nil
            activePhotoProxy = nil
            activePhotoPreviewImage = nil
            activePhotoSourceData = nil
            activePhotoSpecText = photoSpecByClipID[latestItem.id] ?? latestItem.photoFormatBadge
            isPlaying = false
            activeSourceURL = nil
            metadata = latestItem.metadata
            grade = gradesByClipID[latestItem.id] ?? MobileGradeConfiguration(inputProfile: latestItem.metadata?.logProfileHint.suggestedInputProfile ?? .off)
            photoGrade = photoGradesByClipID[latestItem.id] ?? .default
            currentTimeSeconds = savedResumeTimeByClipID[latestItem.id] ?? 0
            durationSeconds = latestItem.metadata?.durationSeconds ?? 0
            activeClipAvailability = .missing
            activeOfflineReason = latestItem.photoLocalIdentifier != nil
                ? "无法访问该系统相册素材，请确认相册中仍保留该素材。"
                : "外接存储已断开，请重新连接读卡器或重新定位文件夹。"
            ensureReachabilityPolling()
            return
        }

        if latestItem.assetType == .photo {
            await openPhotoItem(latestItem)
            return
        }

        activePhotoProxy = nil
        activePhotoPreviewImage = nil
        activePhotoSourceData = nil
        activePhotoSpecText = nil

        if let localIdentifier = latestItem.photoLocalIdentifier {
            await openPhotoLibraryAsset(
                localIdentifier: localIdentifier,
                item: latestItem,
                resumeAtSeconds: savedResumeTimeByClipID[latestItem.id]
            )
        } else {
            await openImportedMedia(
                url: latestItem.url,
                companionResource: nil,
                clipID: latestItem.id,
                isCompanionProxyForCurrentCRM: false,
                resumeAtSeconds: savedResumeTimeByClipID[latestItem.id]
            )
        }
    }

    // MARK: - Media Offline Detection, Auto-Reconnect & Batch Relink

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .background || phase == .inactive {
            persistActiveProject()
            return
        }
        guard phase == .active, activeProject != nil else { return }
        Task {
            await checkMediaAvailability(attemptAutoReconnect: true)
        }
    }

    public func checkMediaAvailability(attemptAutoReconnect: Bool = true) async {
        guard activeProject != nil else { return }
        var didReconnectActiveClip = false
        var didUpdateBindings = false

        for idx in mediaItems.indices {
            var item = mediaItems[idx]
            if let localID = item.photoLocalIdentifier {
                let exists = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).count > 0
                let previous = item.availability
                let next: MediaAvailability = exists ? .available : .missing
                mediaItems[idx].availability = next
                if item.id == selectedClipID {
                    if previous == .available && next == .missing {
                        handleActiveClipOffline(reason: "相册视频已不可访问")
                    } else if (previous == .missing || activeClipAvailability == .missing) && next == .available {
                        didReconnectActiveClip = true
                    }
                }
                continue
            }

            if item.isTemporaryCopy {
                let exists = FileManager.default.fileExists(atPath: item.url.path)
                mediaItems[idx].availability = exists ? .available : .missing
                continue
            }

            var reachable = isURLReachable(item.url, scopeID: item.scopeRootID)
            if !reachable && attemptAutoReconnect {
                if let resolved = tryResolveBookmarkForItem(&item) {
                    mediaItems[idx] = resolved
                    item = resolved
                    reachable = true
                    didUpdateBindings = true
                }
            }

            let previous = mediaItems[idx].availability
            let next: MediaAvailability = reachable ? .available : .missing
            mediaItems[idx].availability = next

            if item.id == selectedClipID {
                if previous == .available && next == .missing {
                    handleActiveClipOffline(reason: "外接存储已断开，媒体离线")
                } else if (previous == .missing || activeClipAvailability == .missing) && next == .available {
                    didReconnectActiveClip = true
                }
            }
        }

        if didUpdateBindings {
            persistActiveProject()
        }

        if let selectedClipID,
           activeClipAvailability == .available,
           let item = mediaItems.first(where: { $0.id == selectedClipID }),
           item.availability == .missing {
            handleActiveClipOffline(reason: "外接存储已断开，媒体离线")
        }

        if didReconnectActiveClip,
           let selectedClipID,
           let recoveredItem = mediaItems.first(where: { $0.id == selectedClipID }) {
            await reloadRecoveredActiveClip(item: recoveredItem)
            showToast("媒体已重新连线")
        }

        updatePollingState()
    }

    public func relinkWithFolder(url: URL) {
        let newResource = SecurityScopedMediaResource(url: url, requiresSecurityScope: true, deleteOnRelease: false)
        guard newResource.isReachable() else {
            newResource.release()
            importErrorMessage = "无法访问所选文件夹。"
            return
        }

        let scanned = MediaBinScanner.scan(urls: [newResource.url])
        guard !scanned.isEmpty else {
            newResource.release()
            showToast("所选文件夹中未发现可用媒体文件")
            return
        }

        let folderKey = "folder_\(url.lastPathComponent)_\(newResource.id.uuidString.prefix(8))"
        retainedResources[newResource.id] = newResource
        if let bookmark = newResource.bookmarkData {
            folderBookmarksByKey[folderKey] = bookmark
            scopeRootKeyByID[newResource.id] = folderKey
        }

        var relinkedCount = 0
        var activeClipWasRelinked = false

        for idx in mediaItems.indices where mediaItems[idx].availability == .missing && mediaItems[idx].photoLocalIdentifier == nil {
            let missingItem = mediaItems[idx]
            if let match = bestScannedMatch(for: missingItem, in: scanned) {
                let fileBookmark = SecurityScopedMediaResource.makeBookmark(for: match.url) ?? newResource.bookmarkData
                mediaItems[idx].url = match.url
                mediaItems[idx].scopeRootID = newResource.id
                mediaItems[idx].relativePath = match.relativePath
                mediaItems[idx].bookmarkData = fileBookmark
                mediaItems[idx].folderBookmarkKey = folderKey
                mediaItems[idx].availability = .available
                relinkedCount += 1
                if missingItem.id == selectedClipID {
                    activeClipWasRelinked = true
                }
            }
        }

        persistActiveProject()

        if activeClipWasRelinked,
           let selectedClipID,
           let recovered = mediaItems.first(where: { $0.id == selectedClipID }) {
            Task {
                await reloadRecoveredActiveClip(item: recovered)
            }
        }

        if relinkedCount > 0 {
            showToast("已重新关联 \(relinkedCount) 个媒体片段")
        } else {
            showToast("未在所选文件夹中匹配到离线素材")
        }
        updatePollingState()
    }

    private func bestScannedMatch(for item: MediaBinItem, in scanned: [ScannedMediaFile]) -> ScannedMediaFile? {
        if let rel = item.relativePath,
           let exactRel = scanned.first(where: { $0.relativePath == rel }) {
            return exactRel
        }
        if let size = item.fileSizeBytes,
           let nameAndSize = scanned.first(where: { $0.url.lastPathComponent == item.filename && $0.fileSizeBytes == size }) {
            return nameAndSize
        }
        return scanned.first(where: { $0.url.lastPathComponent == item.filename })
    }

    private func isURLReachable(_ url: URL, scopeID: UUID?) -> Bool {
        if let scopeID, let scope = retainedResources[scopeID] {
            _ = scope.isReachable()
        }
        let reachable = (try? url.checkResourceIsReachable()) == true
        return reachable && FileManager.default.fileExists(atPath: url.path)
    }

    private func tryResolveBookmarkForItem(_ item: inout MediaBinItem) -> MediaBinItem? {
        if let folderKey = item.folderBookmarkKey,
           let scopeBookmark = folderBookmarksByKey[folderKey],
           let newScope = SecurityScopedMediaResource.resolve(bookmarkData: scopeBookmark) {
            retainedResources[newScope.id] = newScope
            scopeRootKeyByID[newScope.id] = folderKey
            if let fresh = newScope.bookmarkData {
                folderBookmarksByKey[folderKey] = fresh
            }
            if newScope.isDirectory, let rel = item.relativePath {
                let candidate = newScope.url.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    item.url = candidate
                    item.scopeRootID = newScope.id
                    item.availability = .available
                    return item
                }
            } else if FileManager.default.fileExists(atPath: newScope.url.path) {
                item.url = newScope.url
                item.scopeRootID = newScope.id
                item.availability = .available
                return item
            }
        }

        if let fileBookmark = item.bookmarkData ?? MediaBookmarkStore.load(forKey: "file_\(item.filename)"),
           let resolvedFile = SecurityScopedMediaResource.resolve(bookmarkData: fileBookmark) {
            retainedResources[resolvedFile.id] = resolvedFile
            item.url = resolvedFile.url
            item.scopeRootID = resolvedFile.id
            item.bookmarkData = resolvedFile.bookmarkData ?? fileBookmark
            item.availability = .available
            return item
        }

        return nil
    }

    private func handleActiveClipOffline(reason: String) {
        if let selectedClipID {
            if activeAssetType == .photo {
                photoGradesByClipID[selectedClipID] = photoGrade
            } else {
                gradesByClipID[selectedClipID] = grade
                if activeClipAvailability == .available {
                    savedResumeTimeByClipID[selectedClipID] = currentTimeSeconds
                }
            }
            if let idx = mediaItems.firstIndex(where: { $0.id == selectedClipID }) {
                mediaItems[idx].availability = .missing
                if let scopeID = mediaItems[idx].scopeRootID {
                    for i in mediaItems.indices where mediaItems[i].scopeRootID == scopeID {
                        if !isURLReachable(mediaItems[i].url, scopeID: scopeID) {
                            mediaItems[i].availability = .missing
                        }
                    }
                }
            }
            persistActiveProject()
        }

        stopPlaybackLoop()
        activeDecoder?.close()
        activeDecoder = nil
        activePhotoAsset = nil
        isPlaying = false
        activeClipAvailability = .missing
        activeOfflineReason = reason
        ensureReachabilityPolling()
    }

    private func reloadRecoveredActiveClip(item: MediaBinItem) async {
        activeClipAvailability = .available
        activeOfflineReason = nil
        if item.assetType == .photo {
            await openPhotoItem(item)
            return
        }
        let resumeTime = savedResumeTimeByClipID[item.id]
        if let localID = item.photoLocalIdentifier {
            await openPhotoLibraryAsset(localIdentifier: localID, item: item, resumeAtSeconds: resumeTime)
        } else {
            await openImportedMedia(
                url: item.url,
                companionResource: nil,
                clipID: item.id,
                isCompanionProxyForCurrentCRM: false,
                resumeAtSeconds: resumeTime
            )
        }
    }

    private func ensureReachabilityPolling() {
        guard reachabilityPollingTask == nil else { return }
        reachabilityPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.activeProject != nil else { return }
                await self.checkMediaAvailability(attemptAutoReconnect: self.activeClipAvailability == .missing || self.missingItemCount > 0)
            }
        }
    }

    private func updatePollingState() {
        guard activeProject != nil else {
            reachabilityPollingTask?.cancel()
            reachabilityPollingTask = nil
            return
        }
        let needsPolling = isPlaying || activeClipAvailability == .missing || missingItemCount > 0
        if needsPolling {
            ensureReachabilityPolling()
        } else {
            reachabilityPollingTask?.cancel()
            reachabilityPollingTask = nil
        }
    }

    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    // MARK: - Media Opening, PhotoKit Zero-Copy & Thumbnail Cache

    private func enqueueMetadataAndThumbnails(for itemIDs: [UUID]) {
        guard let projectID = activeProject?.id else { return }
        let previous = probeTask
        probeTask = Task {
            await previous?.value
            for id in itemIDs {
                if Task.isCancelled || activeProject?.id != projectID { return }
                guard let idx = mediaItems.firstIndex(where: { $0.id == id }) else { continue }
                let item = mediaItems[idx]
                guard item.availability == .available else { continue }

                if let localID = item.photoLocalIdentifier {
                    if thumbnails[id] == nil, let phThumb = await fetchPhotoThumbnail(localIdentifier: localID) {
                        thumbnails[id] = phThumb
                        ProjectStore.saveThumbnail(phThumb, projectID: projectID, entryID: id)
                    }
                    if item.assetType == .video,
                       mediaItems[idx].metadata == nil,
                       let avAsset = await fetchPhotoAVAsset(localIdentifier: localID),
                       let probed = try? await AVFoundationFrameDecoder.probeMetadataAndOrientation(
                           asset: avAsset,
                           filename: item.filename,
                           fileSizeBytes: item.fileSizeBytes
                       ) {
                        if let currentIdx = mediaItems.firstIndex(where: { $0.id == id }) {
                            mediaItems[currentIdx].metadata = probed.metadata
                        }
                    }
                    continue
                }

                if item.assetType == .photo {
                    let engine = photoEngine
                    let fileURL = item.url
                    if photoSpecByClipID[id] == nil {
                        let badge = await Task.detached(priority: .utility) {
                            engine.probeSpecBadge(from: fileURL)
                        }.value
                        photoSpecByClipID[id] = badge
                    }
                    if thumbnails[id] == nil {
                        let cgBox = await Task.detached(priority: .utility) {
                            SendableCGImageBox(image: engine.generateThumbnail(from: fileURL))
                        }.value
                        if let cgImg = cgBox.image {
                            let img = UIImage(cgImage: cgImg)
                            thumbnails[id] = img
                            ProjectStore.saveThumbnail(img, projectID: projectID, entryID: id)
                        }
                    }
                    continue
                }

                if mediaItems[idx].metadata == nil {
                    if let probed = await MediaBinScanner.probeMetadata(for: item.url) {
                        if let currentIdx = mediaItems.firstIndex(where: { $0.id == id }) {
                            mediaItems[currentIdx].metadata = probed
                        }
                    }
                }
                if thumbnails[id] == nil {
                    if let cgImg = await MediaBinScanner.generateThumbnail(for: item.url) {
                        let img = UIImage(cgImage: cgImg)
                        thumbnails[id] = img
                        ProjectStore.saveThumbnail(img, projectID: projectID, entryID: id)
                    }
                }
            }
            persistActiveProject()
        }
    }

    private func fetchPhotoAVAsset(localIdentifier: String) async -> AVAsset? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let phAsset = result.firstObject else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current

        let box = await withCheckedContinuation { (continuation: CheckedContinuation<SendableAVAssetBox, Never>) in
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options) { avAsset, _, _ in
                continuation.resume(returning: SendableAVAssetBox(asset: avAsset))
            }
        }
        return box.asset
    }

    private func fetchPhotoThumbnail(localIdentifier: String) async -> UIImage? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let phAsset = result.firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast

        let box = await withCheckedContinuation { (continuation: CheckedContinuation<SendableUIImageBox, Never>) in
            PHImageManager.default().requestImage(
                for: phAsset,
                targetSize: CGSize(width: 320, height: 180),
                contentMode: .aspectFill,
                options: options
            ) { image, _ in
                continuation.resume(returning: SendableUIImageBox(image: image))
            }
        }
        return box.image
    }

    private func openPhotoLibraryAsset(
        localIdentifier: String,
        item: MediaBinItem,
        resumeAtSeconds: Double? = nil
    ) async {
        isImporting = true
        importErrorMessage = nil
        defer { isImporting = false }

        guard let avAsset = await fetchPhotoAVAsset(localIdentifier: localIdentifier) else {
            handleActiveClipOffline(reason: "无法从系统相册读取视频，请检查照片权限或 iCloud 状态。")
            return
        }

        do {
            let opened = try await AVFoundationFrameDecoder.open(
                asset: avAsset,
                filename: item.filename,
                fileSizeBytes: item.fileSizeBytes,
                sourceURL: (avAsset as? AVURLAsset)?.url
            )
            stopPlaybackLoop()
            activeDecoder?.close()
            opened.decoder.onPlaybackDidEnd = { [weak self] in
                self?.handlePlaybackDidEnd()
            }
            opened.decoder.onMediaUnavailable = { [weak self] reason in
                self?.handleActiveClipOffline(reason: reason)
            }
            activeDecoder = opened.decoder
            activePhotoAsset = avAsset
            proxyResource?.release()
            proxyResource = nil
            crmStatus = nil

            if let idx = mediaItems.firstIndex(where: { $0.id == item.id }) {
                mediaItems[idx].metadata = opened.decoder.metadata
                mediaItems[idx].availability = .available
            }

            activeClipAvailability = .available
            activeOfflineReason = nil
            activeSourceURL = (avAsset as? AVURLAsset)?.url
            metadata = opened.decoder.metadata
            durationSeconds = opened.decoder.durationSeconds
            isPlaying = false

            let nextGrade = gradesByClipID[item.id]
                ?? MobileGradeConfiguration(inputProfile: opened.decoder.metadata.logProfileHint.suggestedInputProfile)
            grade = nextGrade
            isBeforeAfterHeld = false

            renderer?.updateOrientation(opened.decoder.orientation)
            renderer?.updateGrade(nextGrade)
            renderer?.updateBypassGrading(false)

            if let resumeAtSeconds, resumeAtSeconds > 0.05 {
                let clampedResume = min(resumeAtSeconds, max(0, opened.decoder.durationSeconds))
                currentTimeSeconds = clampedResume
                await opened.decoder.seek(to: clampedResume, accurate: true)
                if let resumedFrame = opened.decoder.pullFrameAtCurrentTime() {
                    renderer?.submitPixelBuffer(resumedFrame.pixelBuffer, presentationTime: resumedFrame.presentationTime)
                } else if let initialFrame = opened.initialFrame {
                    renderer?.submitPixelBuffer(initialFrame.pixelBuffer, presentationTime: initialFrame.presentationTime)
                }
            } else {
                currentTimeSeconds = 0
                if let initialFrame = opened.initialFrame {
                    renderer?.submitPixelBuffer(initialFrame.pixelBuffer, presentationTime: initialFrame.presentationTime)
                }
            }
            persistActiveProject()
        } catch {
            handleActiveClipOffline(reason: error.localizedDescription)
        }
        updatePollingState()
    }

    private func openImportedMedia(
        url: URL,
        companionResource: SecurityScopedMediaResource?,
        clipID: UUID?,
        isCompanionProxyForCurrentCRM: Bool,
        resumeAtSeconds: Double? = nil
    ) async {
        isImporting = true
        importErrorMessage = nil
        defer { isImporting = false }

        do {
            let result = try await ClipImportCoordinator.open(url: url)
            switch result {
            case .playableVideo(let decoder, let initialFrame, let suggestedProfile):
                stopPlaybackLoop()
                activeDecoder?.close()
                decoder.onPlaybackDidEnd = { [weak self] in
                    self?.handlePlaybackDidEnd()
                }
                decoder.onMediaUnavailable = { [weak self] reason in
                    self?.handleActiveClipOffline(reason: reason)
                }
                activeDecoder = decoder
                activePhotoAsset = nil

                if isCompanionProxyForCurrentCRM {
                    proxyResource?.release()
                    proxyResource = companionResource
                    crmStatus?.activeProxyFilename = url.lastPathComponent
                } else {
                    proxyResource?.release()
                    proxyResource = nil
                    crmStatus = nil
                }

                if let clipID, let idx = mediaItems.firstIndex(where: { $0.id == clipID }) {
                    mediaItems[idx].metadata = decoder.metadata
                    mediaItems[idx].availability = .available
                }

                activeClipAvailability = .available
                activeOfflineReason = nil
                activeSourceURL = url
                metadata = decoder.metadata
                durationSeconds = decoder.durationSeconds
                isPlaying = false

                let nextGrade: MobileGradeConfiguration
                if let clipID, let saved = gradesByClipID[clipID] {
                    nextGrade = saved
                } else {
                    nextGrade = MobileGradeConfiguration(inputProfile: suggestedProfile)
                }
                grade = nextGrade
                isBeforeAfterHeld = false

                renderer?.updateOrientation(decoder.orientation)
                renderer?.updateGrade(nextGrade)
                renderer?.updateBypassGrading(false)

                if let resumeAtSeconds, resumeAtSeconds > 0.05 {
                    let clampedResume = min(resumeAtSeconds, max(0, decoder.durationSeconds))
                    currentTimeSeconds = clampedResume
                    await decoder.seek(to: clampedResume, accurate: true)
                    if let resumedFrame = decoder.pullFrameAtCurrentTime() {
                        renderer?.submitPixelBuffer(resumedFrame.pixelBuffer, presentationTime: resumedFrame.presentationTime)
                    } else if let initialFrame {
                        renderer?.submitPixelBuffer(initialFrame.pixelBuffer, presentationTime: initialFrame.presentationTime)
                    }
                } else {
                    currentTimeSeconds = 0
                    if let initialFrame {
                        renderer?.submitPixelBuffer(
                            initialFrame.pixelBuffer,
                            presentationTime: initialFrame.presentationTime
                        )
                    }
                }
                persistActiveProject()

            case .crmContainer(let crmMetadata, let containerInfo, let proxyURL, let isBackendAvailable):
                stopPlaybackLoop()
                activeDecoder?.close()
                activeDecoder = CRMPlaceholderFrameDecoder(metadata: crmMetadata)
                activePhotoAsset = nil
                proxyResource?.release()
                proxyResource = nil
                activeSourceURL = nil
                renderer?.clearFrameAndFlushCache()

                if let clipID, let idx = mediaItems.firstIndex(where: { $0.id == clipID }) {
                    mediaItems[idx].metadata = crmMetadata
                    mediaItems[idx].availability = .available
                }

                activeClipAvailability = .available
                activeOfflineReason = nil
                metadata = crmMetadata
                durationSeconds = crmMetadata.durationSeconds
                currentTimeSeconds = 0
                isPlaying = false
                grade = MobileGradeConfiguration(inputProfile: .canonLog3ToRec709)
                crmStatus = CRMClipStatus(
                    crmURL: url,
                    metadata: crmMetadata,
                    containerInfo: containerInfo,
                    companionProxyURL: proxyURL,
                    isNativeBackendAvailable: isBackendAvailable,
                    activeProxyFilename: nil
                )
                persistActiveProject()
            }
        } catch {
            companionResource?.release()
            handleActiveClipOffline(reason: error.localizedDescription)
        }
        updatePollingState()
    }

    // MARK: - Playback & Scrubbing

    public func togglePlayPause() {
        guard activeClipAvailability == .available,
              let decoder = activeDecoder,
              decoder.canPlayFrames else { return }
        if !decoder.isSourceReachable() {
            handleActiveClipOffline(reason: "外接存储已断开，无法继续播放。")
            return
        }
        if isPlaying {
            pause()
        } else {
            decoder.play()
            isPlaying = true
            startPlaybackLoop()
            ensureReachabilityPolling()
        }
    }

    public func pause() {
        activeDecoder?.pause()
        isPlaying = false
        stopPlaybackLoop()
        if let decoder = activeDecoder {
            currentTimeSeconds = decoder.currentTimeSeconds
            if let selectedClipID {
                savedResumeTimeByClipID[selectedClipID] = currentTimeSeconds
                persistActiveProject()
            }
        }
        updatePollingState()
    }

    private func handlePlaybackDidEnd() {
        isPlaying = false
        stopPlaybackLoop()
        if let decoder = activeDecoder {
            currentTimeSeconds = decoder.currentTimeSeconds
        }
        updatePollingState()
    }

    public func beginScrubbing() {
        isScrubbing = true
        if isPlaying {
            pause()
        }
    }

    public func scrub(to seconds: Double) {
        currentTimeSeconds = min(max(0, seconds), max(0, durationSeconds))
        guard let decoder = activeDecoder, decoder.canPlayFrames else { return }
        Task {
            await decoder.seek(to: currentTimeSeconds, accurate: false)
            pullFrameNow()
        }
    }

    public func endScrubbing(at seconds: Double) {
        isScrubbing = false
        currentTimeSeconds = min(max(0, seconds), max(0, durationSeconds))
        if let selectedClipID {
            savedResumeTimeByClipID[selectedClipID] = currentTimeSeconds
            persistActiveProject()
        }
        guard let decoder = activeDecoder, decoder.canPlayFrames else { return }
        Task {
            await decoder.seek(to: currentTimeSeconds, accurate: true)
            pullFrameNow()
        }
    }

    private func startPlaybackLoop() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopPlaybackLoop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        guard let decoder = activeDecoder else {
            stopPlaybackLoop()
            isPlaying = false
            return
        }
        guard decoder.isPlaying else {
            isPlaying = false
            stopPlaybackLoop()
            currentTimeSeconds = decoder.currentTimeSeconds
            updatePollingState()
            return
        }
        let hostTime = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
        if let frame = decoder.pullFrameForDisplay(hostTime: hostTime) {
            renderer?.submitPixelBuffer(frame.pixelBuffer, presentationTime: frame.presentationTime)
        }
        if !isScrubbing {
            currentTimeSeconds = decoder.currentTimeSeconds
            if let selectedClipID {
                savedResumeTimeByClipID[selectedClipID] = currentTimeSeconds
            }
        }
    }

    private func pullFrameNow() {
        guard let decoder = activeDecoder else { return }
        if let frame = decoder.pullFrameAtCurrentTime() {
            renderer?.submitPixelBuffer(frame.pixelBuffer, presentationTime: frame.presentationTime)
        }
    }

    // MARK: - Grading Controls

    public func setInputProfile(_ profile: ColorInputProfile) {
        grade.inputProfile = profile
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func updateSelectedParameterValue(_ newValue: Double) {
        grade.basic[selectedParameter] = newValue
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func resetSelectedParameter() {
        grade.basic.reset(parameter: selectedParameter)
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func resetAllParameters() {
        grade.basic.reset()
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func setBeforeAfterHeld(_ held: Bool) {
        guard isBeforeAfterHeld != held else { return }
        isBeforeAfterHeld = held
        if activeAssetType == .photo {
            refreshPhotoPreview()
        } else {
            renderer?.updateBypassGrading(held)
        }
    }

    // MARK: - Photo Develop (RAW / Still Decode, Basic Grade, Crop & Full-Res Export)

    private func openPhotoItem(_ item: MediaBinItem) async {
        isImporting = true
        importErrorMessage = nil
        defer { isImporting = false }

        stopPlaybackLoop()
        activeDecoder?.close()
        activeDecoder = nil
        activePhotoAsset = nil
        renderer?.clearFrameAndFlushCache()
        proxyResource?.release()
        proxyResource = nil
        crmStatus = nil
        metadata = nil
        isPlaying = false
        currentTimeSeconds = 0
        durationSeconds = 0
        activeMaskImages = [:]
        selectedMaskID = nil
        isMaskOverlayVisible = false
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil

        let engine = photoEngine
        do {
            let proxy: PhotoProxyPayload
            if let localID = item.photoLocalIdentifier {
                guard let imageDataBox = await fetchPhotoImageData(localIdentifier: localID),
                      let data = imageDataBox.data else {
                    handleActiveClipOffline(reason: "无法从系统相册读取照片，请检查照片权限或 iCloud 状态。")
                    return
                }
                let ext = (item.filename as NSString).pathExtension
                activePhotoSourceData = data
                activePhotoFileExtension = ext
                activeSourceURL = nil
                proxy = try await Task.detached(priority: .userInitiated) {
                    try engine.decodeProxy(from: data, filename: item.filename, fileExtension: ext)
                }.value
            } else {
                guard isURLReachable(item.url, scopeID: item.scopeRootID) else {
                    handleActiveClipOffline(reason: "外接存储已断开或找不到照片文件。")
                    return
                }
                let fileURL = item.url
                activePhotoSourceData = nil
                activePhotoFileExtension = fileURL.pathExtension
                activeSourceURL = fileURL
                proxy = try await Task.detached(priority: .userInitiated) {
                    try engine.decodeProxy(from: fileURL)
                }.value
            }

            activeAssetType = .photo
            activeClipAvailability = .available
            activeOfflineReason = nil
            activePhotoProxy = proxy
            activePhotoSpecText = proxy.specBadge
            photoSpecByClipID[item.id] = proxy.specBadge

            if let idx = mediaItems.firstIndex(where: { $0.id == item.id }) {
                mediaItems[idx].availability = .available
                mediaItems[idx].photoFormatBadge = proxy.formatBadge
            }

            let nextGrade = photoGradesByClipID[item.id] ?? .default
            photoGrade = nextGrade
            photoGradesByClipID[item.id] = nextGrade
            selectedMaskID = nextGrade.masks.first?.id
            isBeforeAfterHeld = false
            isCroppingPhoto = false

            if let initialCG = engine.renderPreviewCGImage(
                proxy: proxy,
                grade: nextGrade,
                showOriginal: false,
                applyCrop: true
            ) {
                activePhotoPreviewImage = UIImage(cgImage: initialCG)
            }
            persistActiveProject()
            if !nextGrade.masks.isEmpty {
                Task { [weak self] in
                    await self?.ensurePhotoMasksLoaded()
                }
            }
        } catch {
            importErrorMessage = error.localizedDescription
        }
        updatePollingState()
    }

    private func fetchPhotoImageData(localIdentifier: String) async -> SendableImageDataBox? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let phAsset = result.firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current

        return await withCheckedContinuation { (continuation: CheckedContinuation<SendableImageDataBox, Never>) in
            PHImageManager.default().requestImageDataAndOrientation(for: phAsset, options: options) { data, dataUTI, _, _ in
                continuation.resume(returning: SendableImageDataBox(data: data, uti: dataUTI))
            }
        }
    }

    public func updateSelectedPhotoParameterValue(_ newValue: Double) {
        photoGrade.setValue(newValue, for: selectedPhotoParameter)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func commitPhotoParameterEdit() {
        persistActiveProject()
    }

    public func resetSelectedPhotoParameter() {
        photoGrade.setValue(0, for: selectedPhotoParameter)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func resetPhotoBasicParameters() {
        photoGrade.resetBasic()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func togglePhotoCropMode(_ enabled: Bool) {
        guard isCroppingPhoto != enabled else { return }
        isCroppingPhoto = enabled
        refreshPhotoPreview()
    }

    public func rotatePhoto90Degrees() {
        photoGrade.rotationQuarterTurns = (photoGrade.rotationQuarterTurns + 1) % 4
        if photoGrade.cropAspect != .free, let proxy = activePhotoProxy {
            let rotated = rotatedSourceAspect(proxy: proxy, turns: photoGrade.rotationQuarterTurns)
            photoGrade.crop = NormalizedCropRect.centered(for: photoGrade.cropAspect, sourceAspect: rotated)
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func setPhotoCropAspect(_ aspect: PhotoCropAspectRatio) {
        photoGrade.cropAspect = aspect
        if aspect != .free, let proxy = activePhotoProxy {
            let aspectRatio = rotatedSourceAspect(proxy: proxy, turns: photoGrade.rotationQuarterTurns)
            photoGrade.crop = NormalizedCropRect.centered(for: aspect, sourceAspect: aspectRatio)
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func updatePhotoCrop(_ rect: NormalizedCropRect) {
        photoGrade.crop = rect
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        persistActiveProject()
    }

    public func resetPhotoCrop() {
        photoGrade.resetCrop()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func rotatedPhotoDimensions() -> (width: Int, height: Int)? {
        guard let proxy = activePhotoProxy else { return nil }
        if photoGrade.rotationQuarterTurns % 2 == 1 {
            return (proxy.sourceHeight, proxy.sourceWidth)
        }
        return (proxy.sourceWidth, proxy.sourceHeight)
    }

    private func rotatedSourceAspect(proxy: PhotoProxyPayload, turns: Int) -> Double {
        let w = (turns % 2 == 1) ? Double(proxy.sourceHeight) : Double(proxy.sourceWidth)
        let h = (turns % 2 == 1) ? Double(proxy.sourceWidth) : Double(proxy.sourceHeight)
        return h > 0 ? (w / h) : 1.5
    }

    // MARK: - AI Photo Masking Workflow

    public func setPhotoMaskEditing(_ on: Bool) {
        isEditingPhotoMasks = on
        if on {
            if selectedMaskID == nil || !photoGrade.masks.contains(where: { $0.id == selectedMaskID }) {
                selectedMaskID = photoGrade.masks.first?.id
            }
        } else {
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
            isMaskOverlayVisible = false
        }
        refreshPhotoPreview()
    }

    public func addPhotoMask(kind: PhotoMaskKind) {
        guard let proxy = activePhotoProxy,
              let clipID = selectedClipID,
              !isGeneratingMask else { return }

        isGeneratingMask = true
        let engine = photoEngine
        let cacheKey = clipID.uuidString

        Task { [weak self] in
            var generatedBox = SendableCIImageBox(image: nil)
            var didThrow = false
            do {
                generatedBox = try await Task.detached(priority: .userInitiated) {
                    SendableCIImageBox(image: try engine.generateMask(kind: kind, proxy: proxy, cacheKey: cacheKey))
                }.value
            } catch {
                didThrow = true
            }

            guard let self else { return }
            self.isGeneratingMask = false

            if didThrow {
                self.showToast("遮罩生成失败")
                return
            }
            guard let maskImage = generatedBox.image else {
                self.showToast(kind.notDetectedMessage)
                return
            }

            guard self.selectedClipID == clipID else { return }
            self.activeMaskImages[kind] = maskImage

            let existingSameKind = self.photoGrade.masks.filter { $0.kind == kind }.count
            let uniqueName = existingSameKind == 0 ? kind.title : "\(kind.title) \(existingSameKind + 1)"
            let layer = PhotoMaskLayer(kind: kind, name: uniqueName)
            self.photoGrade.masks.append(layer)
            self.photoGradesByClipID[clipID] = self.photoGrade
            self.selectedMaskID = layer.id
            self.flashMaskOverlay()
            self.persistActiveProject()
        }
    }

    public func selectPhotoMask(id: UUID) {
        guard photoGrade.masks.contains(where: { $0.id == id }) else { return }
        selectedMaskID = id
        flashMaskOverlay()
    }

    public func toggleSelectedMaskInverted() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].isInverted.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        flashMaskOverlay()
        persistActiveProject()
    }

    public func toggleSelectedMaskEnabled() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].isEnabled.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func deleteSelectedMask() {
        guard let id = selectedMaskID,
              let idx = photoGrade.masks.firstIndex(where: { $0.id == id }) else { return }
        photoGrade.masks.remove(at: idx)
        if photoGrade.masks.isEmpty {
            selectedMaskID = nil
            isMaskOverlayVisible = false
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
        } else {
            let nextIndex = min(idx, photoGrade.masks.count - 1)
            selectedMaskID = photoGrade.masks[nextIndex].id
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func toggleMaskOverlayPinned() {
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        isMaskOverlayVisible.toggle()
        refreshPhotoPreview()
    }

    public func flashMaskOverlay() {
        maskOverlayHideTask?.cancel()
        isMaskOverlayVisible = true
        refreshPhotoPreview()
        maskOverlayHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard let self, !Task.isCancelled else { return }
            self.isMaskOverlayVisible = false
            self.refreshPhotoPreview()
        }
    }

    public func beginMaskAdjustmentDrag() {
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        if isMaskOverlayVisible {
            isMaskOverlayVisible = false
            refreshPhotoPreview()
        }
    }

    public func updateSelectedMaskParameterValue(_ newValue: Double) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].adjustments.setValue(newValue, for: selectedPhotoParameter)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func resetSelectedMaskParameter() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].adjustments.setValue(0, for: selectedPhotoParameter)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func resetSelectedMaskAdjustments() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].adjustments = .zero
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        persistActiveProject()
    }

    public func ensurePhotoMasksLoaded() async {
        guard let proxy = activePhotoProxy, let clipID = selectedClipID else { return }
        let neededKinds = Array(Set(photoGrade.masks.map(\.kind))).filter { activeMaskImages[$0] == nil }
        guard !neededKinds.isEmpty else { return }

        let engine = photoEngine
        let cacheKey = clipID.uuidString
        var loadedAny = false

        for kind in neededKinds {
            if let cached = engine.cachedMask(cacheKey: cacheKey, kind: kind) {
                activeMaskImages[kind] = cached
                loadedAny = true
                continue
            }
            let box = await Task.detached(priority: .userInitiated) {
                SendableCIImageBox(image: try? engine.generateMask(kind: kind, proxy: proxy, cacheKey: cacheKey))
            }.value
            guard selectedClipID == clipID else { return }
            if let img = box.image {
                activeMaskImages[kind] = img
                loadedAny = true
            }
        }

        if loadedAny {
            refreshPhotoPreview()
        }
    }

    private func refreshPhotoPreview() {
        guard let proxy = activePhotoProxy else { return }
        photoRenderGeneration &+= 1
        let targetGeneration = photoRenderGeneration
        let engine = photoEngine
        let snapshotGrade = photoGrade
        let showOriginal = isBeforeAfterHeld
        let applyCrop = !isCroppingPhoto

        var overlay: CIImage?
        if isEditingPhotoMasks,
           isMaskOverlayVisible,
           let layer = selectedMaskLayer,
           let baseMask = activeMaskImages[layer.kind] {
            if layer.isInverted {
                let invert = CIFilter.colorInvert()
                invert.inputImage = baseMask
                overlay = invert.outputImage?.cropped(to: baseMask.extent) ?? baseMask
            } else {
                overlay = baseMask
            }
        }
        let maskBox = SendableMaskSetBox(masks: activeMaskImages, overlay: overlay)

        Task.detached(priority: .userInteractive) {
            let box = SendableCGImageBox(
                image: engine.renderPreviewCGImage(
                    proxy: proxy,
                    grade: snapshotGrade,
                    showOriginal: showOriginal,
                    applyCrop: applyCrop,
                    maskImages: maskBox.masks,
                    overlayMask: maskBox.overlay
                )
            )
            await MainActor.run { [weak self] in
                guard let self, self.photoRenderGeneration == targetGeneration else { return }
                if let cg = box.image {
                    self.activePhotoPreviewImage = UIImage(cgImage: cg)
                }
            }
        }
    }

    // MARK: - Export & Photos Save

    public func prepareExportSheet() {
        guard canExport else { return }
        exportProgress = nil
        exportErrorMessage = nil
        savedToPhotosSuccess = false

        if activeAssetType == .photo {
            if let old = exportedPhotoURL {
                try? FileManager.default.removeItem(at: old)
                exportedPhotoURL = nil
            }
            exportedPhotoDimensions = nil
            exportedPhotoSizeBytes = 0
            photoExportUsedPreviewFallback = false
            isShowingPhotoExportSheet = true
            return
        }

        pause()
        if let old = exportedFileURL {
            try? FileManager.default.removeItem(at: old)
            exportedFileURL = nil
        }
        isShowingExportSheet = true
    }

    public func startPhotoExport() {
        guard activeAssetType == .photo, !isExporting else { return }
        guard activeSourceURL != nil || activePhotoSourceData != nil else { return }
        isExporting = true
        exportErrorMessage = nil
        savedToPhotosSuccess = false

        let format = photoExportFormat
        let baseName = ((selectedMediaItem?.filename ?? "Veyo_Photo") as NSString).deletingPathExtension
        let safeBase = baseName.isEmpty ? "Veyo_Photo" : baseName
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeBase)_Veyo.\(format.fileExtension)")
        let snapshotGrade = photoGrade
        let sourceURL = activeSourceURL
        let sourceData = activePhotoSourceData
        let fileExt = activePhotoFileExtension
        let engine = photoEngine

        exportTask = Task {
            await ensurePhotoMasksLoaded()
            let maskBox = SendableMaskSetBox(masks: activeMaskImages, overlay: nil)
            do {
                let result: PhotoExportResult = try await Task.detached(priority: .userInitiated) {
                    if let sourceData {
                        return try engine.exportFullResolution(
                            fromData: sourceData,
                            filename: "\(safeBase).\(fileExt)",
                            fileExtension: fileExt,
                            grade: snapshotGrade,
                            format: format,
                            outputURL: outURL,
                            maskImages: maskBox.masks
                        )
                    } else if let sourceURL {
                        return try engine.exportFullResolution(
                            fromURL: sourceURL,
                            grade: snapshotGrade,
                            format: format,
                            outputURL: outURL,
                            maskImages: maskBox.masks
                        )
                    } else {
                        throw PhotoEngineError.unreadableImage(safeBase)
                    }
                }.value
                exportedPhotoURL = result.outputURL
                exportedPhotoDimensions = "\(result.pixelWidth) × \(result.pixelHeight)"
                exportedPhotoSizeBytes = result.fileSizeBytes
                photoExportUsedPreviewFallback = result.usedPreviewFallback
            } catch is CancellationError {
                exportErrorMessage = "导出已取消。"
            } catch {
                exportErrorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }

    public func saveExportedPhotoToPhotos() {
        guard let url = exportedPhotoURL else { return }
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                exportErrorMessage = "未获得相册写入权限，请在系统设置中开启“微影”的照片权限。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
                savedToPhotosSuccess = true
            } catch {
                exportErrorMessage = "保存到相册失败：\(error.localizedDescription)"
            }
        }
    }

    public func dismissPhotoExportSheet() {
        if isExporting {
            cancelExport()
        }
        isShowingPhotoExportSheet = false
    }

    public func startExport() {
        guard let renderer, !isExporting else { return }
        guard activePhotoAsset != nil || activeSourceURL != nil else { return }
        isExporting = true
        exportErrorMessage = nil
        savedToPhotosSuccess = false
        exportProgress = ExportProgress(fraction: 0, framesCompleted: 0, estimatedFrames: 1, elapsedSeconds: 0)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Veyo_\(Int(Date().timeIntervalSince1970)).mp4")
        let snapshotGrade = grade
        let snapshotPreset = exportPreset
        let snapshotMeta = metadata
        let photoAsset = activePhotoAsset
        let sourceURL = activeSourceURL

        exportTask = Task {
            let exporter = MobileVideoExporter(renderer: renderer)
            do {
                let resultURL: URL
                if let photoAsset {
                    resultURL = try await exporter.export(
                        asset: photoAsset,
                        outputURL: outputURL,
                        grade: snapshotGrade,
                        preset: snapshotPreset,
                        metadata: snapshotMeta
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.exportProgress = progress
                        }
                    }
                } else if let sourceURL {
                    resultURL = try await exporter.export(
                        sourceURL: sourceURL,
                        outputURL: outputURL,
                        grade: snapshotGrade,
                        preset: snapshotPreset,
                        metadata: snapshotMeta
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.exportProgress = progress
                        }
                    }
                } else {
                    throw MobileExportError.invalidSource("无可用媒体源。")
                }
                exportedFileURL = resultURL
            } catch is CancellationError {
                exportErrorMessage = "导出已取消。"
            } catch {
                exportErrorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }

    public func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
    }

    public func saveExportedVideoToPhotos() {
        guard let url = exportedFileURL else { return }
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                exportErrorMessage = "未获得相册写入权限，请在系统设置中开启“微影”的照片权限。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
                savedToPhotosSuccess = true
            } catch {
                exportErrorMessage = "保存到相册失败：\(error.localizedDescription)"
            }
        }
    }

    public func dismissExportSheet() {
        if isExporting {
            cancelExport()
        }
        isShowingExportSheet = false
    }
}
