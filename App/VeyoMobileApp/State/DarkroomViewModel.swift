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

private struct PhotoRenderRequest: @unchecked Sendable {
    let generation: Int
    let clipID: UUID?
    let proxy: PhotoProxyPayload
    let grade: PhotoGradeSettings
    let showOriginal: Bool
    let applyCrop: Bool
    let maskImages: [PhotoMaskKind: CIImage]
    let overlayMaskLayerID: UUID?
    let visualizeRangeSwatchID: UUID?
    let refineSmartBrushEdges: Bool
}

public enum BatchExportDestination: Sendable, Equatable {
    case photoLibrary
    case shareSheet
}

public struct BatchExportSummary: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let destination: BatchExportDestination
    public let succeededCount: Int
    public let failedCount: Int
    public let cancelled: Bool
    public let errorNotes: [String]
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
    public var developPreviewCache: [UUID: UIImage] = [:]
    public var filterState: MediaBinFilterState = .init()
    public var selectedClipID: UUID?
    public var isScanningFolder: Bool = false
    public var isTransitioningVideoFrame: Bool = false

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
    public var selectedVideoGradeSubTab: PhotoGradeSubTab = .basic
    public var selectedVideoCurveChannel: ToneCurveChannel = .rgb
    public var selectedVideoHSLBand: HSLColorBand = .red
    public var selectedVideoPointColorID: UUID?
    public var isSamplingVideoPointColor: Bool = false
    public var isVisualizingVideoPointColorRange: Bool = false
    public var videoSamplingPreviewImage: UIImage?
    public var videoSamplingContentAspect: CGFloat = 16.0 / 9.0
    public var isBeforeAfterHeld: Bool = false
    public var importedVideoLUTs: [ImportedVideoLUT] = []

    // Photo Develop state
    public var photoGrade: PhotoGradeSettings = .default
    public var selectedPhotoParameter: PhotoGradeParameter = .exposure
    public var selectedGradeSubTab: PhotoGradeSubTab = .basic
    public var selectedCurveChannel: ToneCurveChannel = .rgb
    public var selectedHSLBand: HSLColorBand = .red
    public var selectedPointColorID: UUID?
    public var isSamplingPointColor: Bool = false
    public var isVisualizingPointColorRange: Bool = false
    public var activePhotoHistogram: [Float] = []
    public var isCroppingPhoto: Bool = false
    public var isEditingPhotoMasks: Bool = false
    public var selectedMaskSubTab: PhotoGradeSubTab = .basic
    public var selectedMaskID: UUID?
    public var selectedMaskPointColorID: UUID?
    public var isMaskOverlayVisible: Bool = false
    public var isGeneratingMask: Bool = false
    public var isPaintingMask: Bool = false
    public var brushMode: MaskBrushMode = .add
    public var brushStyle: MaskBrushStyle = .precision
    public var brushRadius: Double = 0.045
    public var brushFeather: Double = 0.45
    public var brushTolerance: Double = 0.35
    public var activePhotoProxy: PhotoProxyPayload?
    public var activePhotoProxyClipID: UUID?
    public var activePhotoPreviewImage: UIImage?
    public var activePhotoSpecText: String?

    // Photo Presets state
    public var userPresets: [PhotoPreset] = []
    public var builtInPresets: [PhotoPreset] { PhotoPreset.builtInPresets }
    public var presetThumbnails: [String: UIImage] = [:]
    public var presetThumbnailsClipID: UUID?
    public var cachedAutoEnhanceRecipe: PhotoPresetRecipe?
    public var isComputingAutoEnhance: Bool = false

    public var isFullscreenPreviewPresented: Bool = false
    public var isDevelopDrawerExpanded: Bool = true
    private var neighborPreloadTask: Task<Void, Never>?
    private var activeDevelopLoadTask: Task<Void, Never>?

    public var isPlaying: Bool = false
    public var durationSeconds: Double = 0
    public var currentTimeSeconds: Double = 0
    public var isScrubbing: Bool = false

    public var isImporting: Bool = false
    public var importErrorMessage: String?

    public var isShowingExportSheet: Bool = false
    public var exportConfig: ExportConfiguration = ExportConfiguration.loadSaved()
    public var exportPreset: ExportPreset = .default
    public var isExporting: Bool = false
    public var exportProgress: ExportProgress?
    public var exportedFileURL: URL?
    public var exportErrorMessage: String?
    public var savedToPhotosSuccess: Bool = false

    // Photo Export state
    public var isShowingPhotoExportSheet: Bool = false
    public var photoExportFormat: PhotoExportFormat = .heic
    public var exportedPhotoURL: URL?
    public var exportedPhotoDimensions: String?
    public var exportedPhotoSizeBytes: Int64 = 0
    public var photoExportUsedPreviewFallback: Bool = false

    // Batch Export state (Export tab)
    public var isBatchExporting: Bool = false
    public var batchExportCurrentIndex: Int = 0
    public var batchExportTotalCount: Int = 0
    public var batchExportCurrentFilename: String = ""
    public var batchExportCurrentItemFraction: Double = 0
    public var batchExportSummary: BatchExportSummary?
    public var batchExportedFileURLs: [URL] = []
    public var isShowingBatchShareSheet: Bool = false
    private var batchExportTask: Task<Void, Never>?
    private var batchExportTempDirectory: URL?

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
    @ObservationIgnored private var persistDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPhotoRenderRequest: PhotoRenderRequest?
    @ObservationIgnored private var isPhotoRenderLoopRunning: Bool = false
    @ObservationIgnored private var isActivelyBrushingStroke: Bool = false
    @ObservationIgnored private let photoRenderQueue = DispatchQueue(label: "com.veyo.mobile.photoRender", qos: .userInteractive)
    private var activePresetBaseRecipe: PhotoPresetRecipe?
    private var presetThumbTask: Task<Void, Never>?
    private var presetThumbnailSignature: String?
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
        let savedExport = ExportConfiguration.loadSaved()
        self.exportConfig = savedExport
        self.photoExportFormat = savedExport.photoFormat
        self.exportPreset = savedExport.videoExportPreset
        self.userPresets = PhotoPresetStore.loadUserPresets()
        self.importedVideoLUTs = VideoLUTStore.loadImportedLUTs()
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

    public var previousMediaItem: MediaBinItem? {
        let items = filteredAndSortedItems
        guard let idx = currentMediaIndexInBin, idx > 0 else { return nil }
        return items[idx - 1]
    }

    public var nextMediaItem: MediaBinItem? {
        let items = filteredAndSortedItems
        guard let idx = currentMediaIndexInBin, idx + 1 < items.count else { return nil }
        return items[idx + 1]
    }

    public var hasPreviousMediaItem: Bool { previousMediaItem != nil }
    public var hasNextMediaItem: Bool { nextMediaItem != nil }

    public func developPreviewImage(for itemID: UUID) -> UIImage? {
        if itemID == selectedClipID, activeAssetType == .photo, let active = activePhotoPreviewImage {
            return active
        }
        return developPreviewCache[itemID] ?? thumbnails[itemID]
    }

    public func effectivePhotoGrade(for id: UUID) -> PhotoGradeSettings {
        if id == selectedClipID && activeAssetType == .photo {
            return photoGrade
        }
        return photoGradesByClipID[id] ?? .default
    }

    public func effectiveVideoGrade(for id: UUID) -> MobileGradeConfiguration {
        if id == selectedClipID && activeAssetType == .video {
            return grade
        }
        return gradesByClipID[id] ?? .default
    }

    public func isItemEdited(_ item: MediaBinItem) -> Bool {
        item.isEdited(
            photoGrade: item.assetType == .photo ? effectivePhotoGrade(for: item.id) : nil,
            videoGrade: item.assetType == .video ? effectiveVideoGrade(for: item.id) : nil
        )
    }

    public var editedItemCount: Int {
        mediaItems.reduce(into: 0) { count, item in
            if isItemEdited(item) { count += 1 }
        }
    }

    public func exportFilteredItems(editFilter: ExportEditFilter) -> [MediaBinItem] {
        let base = filteredAndSortedItems
        switch editFilter {
        case .all:
            return base
        case .edited:
            return base.filter { isItemEdited($0) }
        }
    }

    public var batchExportOverallProgress: Double {
        guard batchExportTotalCount > 0 else { return 0 }
        let completedBase = Double(max(0, batchExportCurrentIndex - 1))
        let frac = (completedBase + min(max(batchExportCurrentItemFraction, 0), 1)) / Double(batchExportTotalCount)
        return min(max(frac, 0), 1)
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

    public var selectedPointColorSwatch: PhotoPointColorSwatch? {
        guard let selectedPointColorID else { return nil }
        return photoGrade.pointColor.swatches.first(where: { $0.id == selectedPointColorID })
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
            flushPendingPersist()
        } else {
            persistDebounceTask?.cancel()
            persistDebounceTask = nil
        }

        stopPlaybackLoop()
        reachabilityPollingTask?.cancel()
        reachabilityPollingTask = nil
        probeTask?.cancel()
        probeTask = nil
        neighborPreloadTask?.cancel()
        neighborPreloadTask = nil
        activeDevelopLoadTask?.cancel()
        activeDevelopLoadTask = nil
        presetThumbTask?.cancel()
        presetThumbTask = nil
        exportTask?.cancel()
        exportTask = nil
        batchExportTask?.cancel()
        batchExportTask = nil
        isBatchExporting = false
        batchExportSummary = nil
        isShowingBatchShareSheet = false
        cleanupBatchExportTempFiles()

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
        developPreviewCache.removeAll()
        presetThumbnails.removeAll()
        presetThumbnailsClipID = nil
        cachedAutoEnhanceRecipe = nil
        activePresetBaseRecipe = nil
        presetThumbnailSignature = nil
        isComputingAutoEnhance = false
        isTransitioningVideoFrame = false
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
        selectedVideoPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        photoGrade = .default
        activePhotoProxy = nil
        activePhotoProxyClipID = nil
        activePhotoPreviewImage = nil
        activePhotoSpecText = nil
        activePhotoSourceData = nil
        activePhotoFileExtension = ""
        isCroppingPhoto = false
        isEditingPhotoMasks = false
        selectedMaskID = nil
        selectedMaskPointColorID = nil
        isMaskOverlayVisible = false
        isGeneratingMask = false
        isPaintingMask = false
        isActivelyBrushingStroke = false
        isSamplingPointColor = false
        isVisualizingPointColorRange = false
        selectedPointColorID = nil
        selectedMaskPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        selectedVideoPointColorID = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        activePhotoHistogram = []
        pendingPhotoRenderRequest = nil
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
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        guard let project = buildUpdatedProjectSnapshot() else { return }
        ProjectStore.saveProject(project)
    }

    public func schedulePersistActiveProject(delayMilliseconds: Int = 300) {
        persistDebounceTask?.cancel()
        persistDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard let self, !Task.isCancelled else { return }
            guard let project = self.buildUpdatedProjectSnapshot() else { return }
            ProjectStore.saveProjectAsync(project)
        }
    }

    public func flushPendingPersist() {
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        guard let project = buildUpdatedProjectSnapshot() else { return }
        ProjectStore.saveProject(project)
    }

    private func buildUpdatedProjectSnapshot() -> VeyoProject? {
        guard var project = activeProject else { return nil }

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
        return project
    }

    public func switchTab(to tab: WorkspaceTab) {
        guard activeTab != tab else { return }
        if tab != .develop {
            if isFullscreenPreviewPresented {
                exitFullscreenPreview()
            }
            if isPlaying {
                pause()
            }
            if isPaintingMask {
                isPaintingMask = false
                isActivelyBrushingStroke = false
                isMaskOverlayVisible = false
            }
            if isSamplingVideoPointColor || isVisualizingVideoPointColorRange {
                isSamplingVideoPointColor = false
                isVisualizingVideoPointColorRange = false
                videoSamplingPreviewImage = nil
                renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
            }
            neighborPreloadTask?.cancel()
            neighborPreloadTask = nil
            activeDevelopLoadTask?.cancel()
            activeDevelopLoadTask = nil
            presetThumbTask?.cancel()
            presetThumbTask = nil
            developPreviewCache.removeAll()
            isTransitioningVideoFrame = false
            flushPendingPersist()
        }
        activeTab = tab
        if tab == .develop {
            preloadAdjacentDevelopPreviews()
            Task {
                await checkMediaAvailability(attemptAutoReconnect: true)
            }
        }
    }

    public func navigateRelative(offset: Int) {
        guard offset != 0 else { return }
        let items = filteredAndSortedItems
        guard let currentIndex = currentMediaIndexInBin else { return }
        let targetIndex = currentIndex + offset
        guard items.indices.contains(targetIndex) else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let targetItem = items[targetIndex]
        activeDevelopLoadTask?.cancel()
        prepareImmediateDevelopSwitch(to: targetItem)
        activeDevelopLoadTask = Task { [weak self] in
            await self?.finishLoadingDevelopItem(targetItem, suppressLoadingOverlay: true)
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
        if isPaintingMask {
            isPaintingMask = false
            isActivelyBrushingStroke = false
        }
        if isSamplingPointColor {
            isSamplingPointColor = false
        }
        if isVisualizingPointColorRange {
            isVisualizingPointColorRange = false
            if activeAssetType == .photo {
                refreshPhotoPreview()
            }
        }
        if isSamplingVideoPointColor {
            isSamplingVideoPointColor = false
            videoSamplingPreviewImage = nil
        }
        if isVisualizingVideoPointColorRange {
            isVisualizingVideoPointColorRange = false
            renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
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
        selectedVideoPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        photoGrade = .default
        activePhotoProxy = nil
        activePhotoProxyClipID = nil
        activePhotoPreviewImage = nil
        activePhotoSpecText = nil
        activePhotoSourceData = nil
        activePhotoFileExtension = ""
        isCroppingPhoto = false
        isEditingPhotoMasks = false
        isPaintingMask = false
        isActivelyBrushingStroke = false
        selectedMaskID = nil
        selectedMaskPointColorID = nil
        isMaskOverlayVisible = false
        isGeneratingMask = false
        isSamplingPointColor = false
        isVisualizingPointColorRange = false
        selectedPointColorID = nil
        selectedMaskPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        selectedVideoPointColorID = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        activePhotoHistogram = []
        pendingPhotoRenderRequest = nil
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
        activeDevelopLoadTask?.cancel()
        prepareImmediateDevelopSwitch(to: item)
        await finishLoadingDevelopItem(item, suppressLoadingOverlay: false)
    }

    private func prepareImmediateDevelopSwitch(to item: MediaBinItem) {
        if let currentID = selectedClipID {
            if activeAssetType == .photo {
                photoGradesByClipID[currentID] = photoGrade
            } else {
                gradesByClipID[currentID] = grade
                if activeClipAvailability == .available {
                    savedResumeTimeByClipID[currentID] = currentTimeSeconds
                }
            }
            flushPendingPersist()
        }
        selectedClipID = item.id
        activeAssetType = item.assetType
        if isBeforeAfterHeld {
            isBeforeAfterHeld = false
            renderer?.updateBypassGrading(false)
        }
        isCroppingPhoto = false
        isEditingPhotoMasks = false
        isPaintingMask = false
        isActivelyBrushingStroke = false
        isMaskOverlayVisible = false
        isSamplingPointColor = false
        isVisualizingPointColorRange = false
        selectedPointColorID = nil
        selectedMaskPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        selectedVideoPointColorID = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        activePhotoHistogram = []
        pendingPhotoRenderRequest = nil
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        presetThumbTask?.cancel()
        presetThumbTask = nil
        presetThumbnails.removeAll()
        presetThumbnailsClipID = nil
        cachedAutoEnhanceRecipe = nil
        activePresetBaseRecipe = nil
        presetThumbnailSignature = nil
        isComputingAutoEnhance = false
        activeTab = .develop

        if item.assetType == .photo {
            isTransitioningVideoFrame = false
            activePhotoProxy = nil
            activePhotoProxyClipID = nil
            activePhotoPreviewImage = developPreviewCache[item.id] ?? thumbnails[item.id]
            activePhotoSpecText = photoSpecByClipID[item.id] ?? item.photoFormatBadge
            activeClipAvailability = item.availability
        } else {
            isTransitioningVideoFrame = true
            stopPlaybackLoop()
            activePhotoProxy = nil
            activePhotoProxyClipID = nil
            activePhotoPreviewImage = nil
            activePhotoSourceData = nil
            activePhotoSpecText = nil
            metadata = item.metadata
            activeClipAvailability = item.availability
        }

        preloadAdjacentDevelopPreviews()
    }

    private func finishLoadingDevelopItem(_ item: MediaBinItem, suppressLoadingOverlay: Bool) async {
        await checkMediaAvailability(attemptAutoReconnect: true)
        guard selectedClipID == item.id, !Task.isCancelled else { return }

        let latestItem = mediaItems.first(where: { $0.id == item.id }) ?? item
        if latestItem.availability == .missing {
            isTransitioningVideoFrame = false
            stopPlaybackLoop()
            activeDecoder?.close()
            activeDecoder = nil
            activePhotoAsset = nil
            activePhotoProxy = nil
            activePhotoProxyClipID = nil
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
            await openPhotoItem(latestItem, suppressLoadingOverlay: suppressLoadingOverlay)
            return
        }

        activePhotoProxy = nil
        activePhotoProxyClipID = nil
        activePhotoPreviewImage = nil
        activePhotoSourceData = nil
        activePhotoSpecText = nil

        if let localIdentifier = latestItem.photoLocalIdentifier {
            await openPhotoLibraryAsset(
                localIdentifier: localIdentifier,
                item: latestItem,
                resumeAtSeconds: savedResumeTimeByClipID[latestItem.id],
                suppressLoadingOverlay: suppressLoadingOverlay
            )
        } else {
            await openImportedMedia(
                url: latestItem.url,
                companionResource: nil,
                clipID: latestItem.id,
                isCompanionProxyForCurrentCRM: false,
                resumeAtSeconds: savedResumeTimeByClipID[latestItem.id],
                suppressLoadingOverlay: suppressLoadingOverlay
            )
        }
    }

    private func trimDevelopPreviewCache() {
        let allowed = Set([previousMediaItem?.id, selectedClipID, nextMediaItem?.id].compactMap { $0 })
        guard !allowed.isEmpty else {
            developPreviewCache.removeAll()
            return
        }
        for key in Array(developPreviewCache.keys) where !allowed.contains(key) {
            developPreviewCache.removeValue(forKey: key)
        }
    }

    private func storeDevelopPreview(_ image: UIImage, for clipID: UUID) {
        developPreviewCache[clipID] = image
        trimDevelopPreviewCache()
    }

    public func preloadAdjacentDevelopPreviews() {
        trimDevelopPreviewCache()
        neighborPreloadTask?.cancel()
        guard activeTab == .develop, let activeID = selectedClipID else { return }

        let targets = [nextMediaItem, previousMediaItem].compactMap { $0 }
        guard !targets.isEmpty else { return }

        let engine = photoEngine
        neighborPreloadTask = Task(priority: .utility) { [weak self] in
            for target in targets {
                guard let self,
                      !Task.isCancelled,
                      self.selectedClipID == activeID,
                      self.activeTab == .develop else { return }
                if self.developPreviewCache[target.id] != nil { continue }
                guard target.availability == .available else { continue }

                var loadedImage: UIImage?
                if let localID = target.photoLocalIdentifier {
                    loadedImage = await self.fetchPhotoPreviewImage(localIdentifier: localID, maxPixelSize: 1280)
                } else if target.assetType == .photo {
                    if self.isURLReachable(target.url, scopeID: target.scopeRootID) {
                        let fileURL = target.url
                        let box = await Task.detached(priority: .background) {
                            SendableCGImageBox(image: engine.generateThumbnail(from: fileURL, maxPixelSize: 1280))
                        }.value
                        if let cg = box.image {
                            loadedImage = UIImage(cgImage: cg)
                        }
                    }
                } else {
                    if self.isURLReachable(target.url, scopeID: target.scopeRootID) {
                        let fileURL = target.url
                        let box = await Task.detached(priority: .background) {
                            SendableCGImageBox(image: await MediaBinScanner.generateThumbnail(for: fileURL, maxPixelSize: 1280))
                        }.value
                        if let cg = box.image {
                            loadedImage = UIImage(cgImage: cg)
                        }
                    }
                }

                guard !Task.isCancelled,
                      self.selectedClipID == activeID,
                      self.activeTab == .develop,
                      let loadedImage else { continue }
                self.storeDevelopPreview(loadedImage, for: target.id)
            }
        }
    }

    private func fetchPhotoPreviewImage(localIdentifier: String, maxPixelSize: CGFloat) async -> UIImage? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let phAsset = result.firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast

        let box = await withCheckedContinuation { (continuation: CheckedContinuation<SendableUIImageBox, Never>) in
            PHImageManager.default().requestImage(
                for: phAsset,
                targetSize: CGSize(width: maxPixelSize, height: maxPixelSize),
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                continuation.resume(returning: SendableUIImageBox(image: image))
            }
        }
        return box.image
    }

    // MARK: - Media Offline Detection, Auto-Reconnect & Batch Relink

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .background || phase == .inactive {
            flushPendingPersist()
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
        resumeAtSeconds: Double? = nil,
        suppressLoadingOverlay: Bool = false
    ) async {
        if !suppressLoadingOverlay {
            isImporting = true
        }
        importErrorMessage = nil
        defer {
            if !suppressLoadingOverlay {
                isImporting = false
            }
            if selectedClipID == item.id {
                isTransitioningVideoFrame = false
            }
        }

        guard let avAsset = await fetchPhotoAVAsset(localIdentifier: localIdentifier) else {
            guard selectedClipID == item.id && !Task.isCancelled else { return }
            handleActiveClipOffline(reason: "无法从系统相册读取视频，请检查照片权限或 iCloud 状态。")
            return
        }
        guard selectedClipID == item.id && !Task.isCancelled else { return }

        do {
            let opened = try await AVFoundationFrameDecoder.open(
                asset: avAsset,
                filename: item.filename,
                fileSizeBytes: item.fileSizeBytes,
                sourceURL: (avAsset as? AVURLAsset)?.url
            )
            guard selectedClipID == item.id && !Task.isCancelled else {
                opened.decoder.close()
                return
            }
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
            selectedVideoPointColorID = nextGrade.pointColor.swatches.first?.id
            isSamplingVideoPointColor = false
            isVisualizingVideoPointColorRange = false
            videoSamplingPreviewImage = nil
            isBeforeAfterHeld = false

            renderer?.updateOrientation(opened.decoder.orientation)
            renderer?.updateGrade(nextGrade)
            renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
            renderer?.updateBypassGrading(false)

            await presentInitialVideoFrame(
                decoder: opened.decoder,
                asset: avAsset,
                targetSeconds: resumeAtSeconds ?? 0,
                initialPixelBuffer: opened.initialFrame?.pixelBuffer,
                initialPresentationTime: opened.initialFrame?.presentationTime,
                clipID: item.id
            )
            guard selectedClipID == item.id && !Task.isCancelled else { return }
            persistActiveProject()
        } catch {
            guard selectedClipID == item.id && !Task.isCancelled else { return }
            handleActiveClipOffline(reason: error.localizedDescription)
        }
        updatePollingState()
    }

    private func openImportedMedia(
        url: URL,
        companionResource: SecurityScopedMediaResource?,
        clipID: UUID?,
        isCompanionProxyForCurrentCRM: Bool,
        resumeAtSeconds: Double? = nil,
        suppressLoadingOverlay: Bool = false
    ) async {
        if !suppressLoadingOverlay {
            isImporting = true
        }
        importErrorMessage = nil
        defer {
            if !suppressLoadingOverlay {
                isImporting = false
            }
            if clipID == nil || selectedClipID == clipID {
                isTransitioningVideoFrame = false
            }
        }

        do {
            let result = try await ClipImportCoordinator.open(url: url)
            if let clipID, (selectedClipID != clipID || Task.isCancelled) {
                if case .playableVideo(let decoder, _, _) = result {
                    decoder.close()
                }
                companionResource?.release()
                return
            }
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
                selectedVideoPointColorID = nextGrade.pointColor.swatches.first?.id
                isSamplingVideoPointColor = false
                isVisualizingVideoPointColorRange = false
                videoSamplingPreviewImage = nil
                isBeforeAfterHeld = false

                renderer?.updateOrientation(decoder.orientation)
                renderer?.updateGrade(nextGrade)
                renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
                renderer?.updateBypassGrading(false)

                await presentInitialVideoFrame(
                    decoder: decoder,
                    asset: AVURLAsset(url: url),
                    targetSeconds: resumeAtSeconds ?? 0,
                    initialPixelBuffer: initialFrame?.pixelBuffer,
                    initialPresentationTime: initialFrame?.presentationTime,
                    clipID: clipID
                )
                if let clipID, (selectedClipID != clipID || Task.isCancelled) { return }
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
            if clipID == nil || (selectedClipID == clipID && !Task.isCancelled) {
                handleActiveClipOffline(reason: error.localizedDescription)
            }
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

    private func presentInitialVideoFrame(
        decoder: any VideoFrameDecoder,
        asset: AVAsset,
        targetSeconds: Double,
        initialPixelBuffer: CVPixelBuffer?,
        initialPresentationTime: CMTime?,
        clipID: UUID?
    ) async {
        let clampedTarget = max(0, min(targetSeconds, max(0, decoder.durationSeconds)))
        if clampedTarget > 0.05 {
            currentTimeSeconds = clampedTarget
            await decoder.seek(to: clampedTarget, accurate: true)
            if let clipID, (selectedClipID != clipID || Task.isCancelled) { return }
            if let resumedFrame = decoder.pullFrameAtCurrentTime() {
                renderer?.submitPixelBuffer(resumedFrame.pixelBuffer, presentationTime: resumedFrame.presentationTime)
                renderer?.forceRedraw()
                return
            }
        } else {
            currentTimeSeconds = 0
            if let initialPixelBuffer, let initialPresentationTime {
                renderer?.submitPixelBuffer(initialPixelBuffer, presentationTime: initialPresentationTime)
                renderer?.forceRedraw()
                return
            }
            await decoder.seek(to: 0, accurate: true)
            if let clipID, (selectedClipID != clipID || Task.isCancelled) { return }
            if let frame0 = decoder.pullFrameAtCurrentTime() {
                renderer?.submitPixelBuffer(frame0.pixelBuffer, presentationTime: frame0.presentationTime)
                renderer?.forceRedraw()
                return
            }
            try? await Task.sleep(for: .milliseconds(35))
            if let clipID, (selectedClipID != clipID || Task.isCancelled) { return }
            if let retryFrame = decoder.pullFrameAtCurrentTime() {
                renderer?.submitPixelBuffer(retryFrame.pixelBuffer, presentationTime: retryFrame.presentationTime)
                renderer?.forceRedraw()
                return
            }
        }

        if let initialPixelBuffer, let initialPresentationTime {
            renderer?.submitPixelBuffer(initialPixelBuffer, presentationTime: initialPresentationTime)
            renderer?.forceRedraw()
            return
        }

        let fallbackTime = clampedTarget > 0.05
            ? CMTime(seconds: clampedTarget, preferredTimescale: 600)
            : .zero
        if let fallbackBuffer = await generateFallbackPixelBuffer(asset: asset, at: fallbackTime) {
            if let clipID, (selectedClipID != clipID || Task.isCancelled) { return }
            renderer?.submitPixelBuffer(fallbackBuffer, presentationTime: fallbackTime)
            renderer?.forceRedraw()
        }
    }

    private func generateFallbackPixelBuffer(asset: AVAsset, at time: CMTime) async -> CVPixelBuffer? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = false
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let result = try? await generator.image(at: time) else {
            return nil
        }
        return Self.makeBGRA32PixelBuffer(from: result.image)
    }

    private static func makeBGRA32PixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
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

    // MARK: - Video Tone Curve, HSL Color Mixer & Point Color

    public func setVideoGradeSubTab(_ tab: PhotoGradeSubTab) {
        selectedVideoGradeSubTab = tab
        if tab != .mixer {
            if isSamplingVideoPointColor {
                isSamplingVideoPointColor = false
                videoSamplingPreviewImage = nil
            }
            if isVisualizingVideoPointColorRange {
                isVisualizingVideoPointColorRange = false
                syncVideoPointColorVisualization()
            }
        }
    }

    public func setVideoToneCurve(_ curve: ToneCurveSettings) {
        grade.toneCurve = curve
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
    }

    public func setVideoColorMixer(_ mixer: PhotoColorMixerSettings) {
        grade.colorMixer = mixer
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
    }

    public func setVideoPointColor(_ pointColor: PhotoPointColorSettings) {
        grade.pointColor = pointColor
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        syncVideoPointColorVisualization()
    }

    public func commitVideoColorTools() {
        schedulePersistActiveProject()
    }

    public func setSamplingVideoPointColor(_ sampling: Bool) {
        if sampling {
            if isPlaying {
                pause()
            }
            if isBeforeAfterHeld {
                setBeforeAfterHeld(false)
            }
            if isVisualizingVideoPointColorRange {
                isVisualizingVideoPointColorRange = false
                syncVideoPointColorVisualization()
            }
            if let captured = renderer?.captureCurrentFrameForColorSampling() {
                videoSamplingPreviewImage = UIImage(cgImage: captured.cgImage)
                videoSamplingContentAspect = captured.aspect
                isSamplingVideoPointColor = true
            } else {
                videoSamplingPreviewImage = nil
                isSamplingVideoPointColor = false
                showToast("当前视频帧尚未就绪，请稍后再试")
            }
        } else {
            isSamplingVideoPointColor = false
            videoSamplingPreviewImage = nil
        }
    }

    @discardableResult
    public func addVideoPointColorSwatch(hsl: PhotoHSLColor) -> Bool {
        isSamplingVideoPointColor = false
        videoSamplingPreviewImage = nil
        guard grade.pointColor.swatches.count < PhotoPointColorSettings.maxSwatches else {
            showToast("最多支持 8 个点颜色样本")
            return false
        }
        let swatch = PhotoPointColorSwatch(sampledColorHSL: hsl)
        grade.pointColor.swatches.append(swatch)
        grade.pointColor.isEnabled = true
        selectedVideoPointColorID = swatch.id
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        syncVideoPointColorVisualization()
        schedulePersistActiveProject()
        return true
    }

    public func selectVideoPointColorSwatch(id: UUID) {
        guard grade.pointColor.swatches.contains(where: { $0.id == id }) else { return }
        selectedVideoPointColorID = id
        if isVisualizingVideoPointColorRange {
            syncVideoPointColorVisualization()
        }
    }

    public func deleteVideoPointColorSwatch(id: UUID) {
        guard let idx = grade.pointColor.swatches.firstIndex(where: { $0.id == id }) else { return }
        grade.pointColor.swatches.remove(at: idx)
        if grade.pointColor.swatches.isEmpty {
            selectedVideoPointColorID = nil
            isVisualizingVideoPointColorRange = false
        } else if selectedVideoPointColorID == id {
            let nextIdx = min(idx, grade.pointColor.swatches.count - 1)
            selectedVideoPointColorID = grade.pointColor.swatches[nextIdx].id
        }
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        syncVideoPointColorVisualization()
        schedulePersistActiveProject()
    }

    public func toggleVisualizeVideoPointColorRange() {
        isVisualizingVideoPointColorRange.toggle()
        syncVideoPointColorVisualization()
    }

    public func resetAllVideoPointColor() {
        grade.pointColor.resetAll()
        selectedVideoPointColorID = nil
        isVisualizingVideoPointColorRange = false
        isSamplingVideoPointColor = false
        videoSamplingPreviewImage = nil
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        syncVideoPointColorVisualization()
        schedulePersistActiveProject()
    }

    private func syncVideoPointColorVisualization() {
        let selectedIdx: Int
        if let id = selectedVideoPointColorID,
           let idx = grade.pointColor.swatches.firstIndex(where: { $0.id == id }) {
            selectedIdx = idx
        } else {
            selectedIdx = -1
        }
        let active = isVisualizingVideoPointColorRange && !grade.pointColor.swatches.isEmpty
        renderer?.updatePointColorVisualization(enabled: active, selectedIndex: selectedIdx)
    }

    public func setVideoLookPreset(_ presetID: String?) {
        let normalizedID = (presetID?.isEmpty == true) ? nil : presetID
        grade.lookPresetID = normalizedID
        if normalizedID != nil && grade.lutIntensity <= 1e-4 {
            grade.lutIntensity = 1.0
        }
        if let normalizedID, VideoBuiltInLook.from(presetID: normalizedID) == nil {
            renderer?.preloadCustomLUT(id: normalizedID)
        }
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func updateVideoLUTIntensity(_ newValue: Double) {
        let clamped = min(max(newValue, 0.0), 1.0)
        grade.lutIntensity = clamped
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func resetVideoLUT() {
        grade.inputProfile = .off
        grade.lookPresetID = nil
        grade.lutIntensity = 1.0
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func importCubeLUTs(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        var lastImported: ImportedVideoLUT?
        var lastError: String?

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            let ext = url.pathExtension.lowercased()
            guard ext == "cube" else {
                lastError = "仅支持导入 .cube 格式的 3D LUT 文件（\(url.lastPathComponent)）。"
                continue
            }

            do {
                let data = try Data(contentsOf: url)
                let parsed = try CubeLUTParser.parse(data: data)
                let fallbackStem = url.deletingPathExtension().lastPathComponent
                let title = parsed.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName = (title?.isEmpty == false) ? title! : fallbackStem
                let saved = try VideoLUTStore.saveImportedLUTFile(
                    data: data,
                    name: displayName,
                    gridSize: parsed.size
                )
                lastImported = saved
            } catch {
                lastError = error.localizedDescription
            }
        }

        importedVideoLUTs = VideoLUTStore.loadImportedLUTs()

        if let lastImported {
            if activeAssetType == .video && selectedClipID != nil {
                setVideoLookPreset(lastImported.id)
            } else {
                renderer?.preloadCustomLUT(id: lastImported.id)
            }
            showToast("已导入 LUT：\(lastImported.name)")
        }
        if let lastError {
            importErrorMessage = lastError
        }
    }

    public func deleteImportedVideoLUT(_ lut: ImportedVideoLUT) {
        importedVideoLUTs = VideoLUTStore.deleteImportedLUT(id: lut.id)
        renderer?.evictCachedLUT(id: lut.id)

        var affectedActive = false
        if grade.lookPresetID == lut.id {
            grade.lookPresetID = nil
            grade.lutIntensity = 1.0
            affectedActive = true
        }
        for (clipID, var savedGrade) in gradesByClipID where savedGrade.lookPresetID == lut.id {
            savedGrade.lookPresetID = nil
            savedGrade.lutIntensity = 1.0
            gradesByClipID[clipID] = savedGrade
        }
        if affectedActive {
            renderer?.updateGrade(grade)
        }
        persistActiveProject()
        showToast("已删除 LUT：\(lut.name)")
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

    public func toggleBeforeAfter() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        setBeforeAfterHeld(!isBeforeAfterHeld)
    }

    // MARK: - Photo Develop (RAW / Still Decode, Basic Grade, Crop & Full-Res Export)

    private func openPhotoItem(_ item: MediaBinItem, suppressLoadingOverlay: Bool = false) async {
        if !suppressLoadingOverlay {
            isImporting = true
        }
        importErrorMessage = nil
        defer {
            if !suppressLoadingOverlay {
                isImporting = false
            }
        }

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
        selectedMaskPointColorID = nil
        isMaskOverlayVisible = false
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil

        let engine = photoEngine
        do {
            let proxy: PhotoProxyPayload
            if let localID = item.photoLocalIdentifier {
                guard let imageDataBox = await fetchPhotoImageData(localIdentifier: localID),
                      let data = imageDataBox.data else {
                    guard selectedClipID == item.id && !Task.isCancelled else { return }
                    handleActiveClipOffline(reason: "无法从系统相册读取照片，请检查照片权限或 iCloud 状态。")
                    return
                }
                guard selectedClipID == item.id && !Task.isCancelled else { return }
                let ext = (item.filename as NSString).pathExtension
                activePhotoSourceData = data
                activePhotoFileExtension = ext
                activeSourceURL = nil
                proxy = try await Task.detached(priority: .userInitiated) {
                    try engine.decodeProxy(from: data, filename: item.filename, fileExtension: ext)
                }.value
            } else {
                guard isURLReachable(item.url, scopeID: item.scopeRootID) else {
                    guard selectedClipID == item.id && !Task.isCancelled else { return }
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

            guard selectedClipID == item.id && !Task.isCancelled else { return }

            activeAssetType = .photo
            activeClipAvailability = .available
            activeOfflineReason = nil
            activePhotoProxy = proxy
            activePhotoProxyClipID = item.id
            activePhotoSpecText = proxy.specBadge
            photoSpecByClipID[item.id] = proxy.specBadge

            if let idx = mediaItems.firstIndex(where: { $0.id == item.id }) {
                mediaItems[idx].availability = .available
                mediaItems[idx].photoFormatBadge = proxy.formatBadge
            }

            let nextGrade = photoGradesByClipID[item.id] ?? .default
            photoGrade = nextGrade
            photoGradesByClipID[item.id] = nextGrade
            activePresetBaseRecipe = resolvePresetRecipe(for: nextGrade.activePresetID)
            selectedMaskID = nextGrade.masks.first?.id
            selectedMaskPointColorID = nextGrade.masks.first?.adjustments.pointColor.swatches.first?.id
            selectedPointColorID = nextGrade.pointColor.swatches.first?.id
            isPaintingMask = false
            isActivelyBrushingStroke = false
            isSamplingPointColor = false
            isVisualizingPointColorRange = false
            isBeforeAfterHeld = false
            isCroppingPhoto = false

            refreshPhotoPreview()
            schedulePersistActiveProject()
            let clipID = item.id
            let shouldCacheAutoRecipe = (nextGrade.activePresetID == PhotoPreset.autoEnhanceID)
            Task.detached(priority: .utility) { [weak self] in
                let bins = engine.computeHistogram(for: proxy)
                let autoRecipe = shouldCacheAutoRecipe ? engine.computeAutoEnhanceRecipe(for: proxy) : nil
                await MainActor.run { [weak self] in
                    guard let self, self.selectedClipID == clipID else { return }
                    self.activePhotoHistogram = bins
                    if let autoRecipe {
                        self.cachedAutoEnhanceRecipe = autoRecipe
                        if self.photoGrade.activePresetID == PhotoPreset.autoEnhanceID {
                            self.activePresetBaseRecipe = autoRecipe
                        }
                    }
                }
            }
            if nextGrade.masks.contains(where: { $0.kind != .brush }) {
                Task { [weak self] in
                    await self?.ensurePhotoMasksLoaded()
                }
            }
        } catch {
            if selectedClipID == item.id && !Task.isCancelled {
                importErrorMessage = error.localizedDescription
            }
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
        schedulePersistActiveProject()
    }

    public func resetSelectedPhotoParameter() {
        photoGrade.setValue(0, for: selectedPhotoParameter)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetPhotoBasicParameters() {
        photoGrade.resetBasic()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    // MARK: - Photo Presets & Smart Auto-Enhance

    private func resolvePresetRecipe(for presetID: String?) -> PhotoPresetRecipe? {
        guard let presetID else { return nil }
        if presetID == PhotoPreset.autoEnhanceID {
            return cachedAutoEnhanceRecipe
        }
        if let builtIn = builtInPresets.first(where: { $0.id == presetID }) {
            return builtIn.recipe
        }
        if let user = userPresets.first(where: { $0.id == presetID }) {
            return user.recipe
        }
        return nil
    }

    public func applyOriginalPreset() {
        photoGrade.resetColorAndAtmosphere()
        activePresetBaseRecipe = nil
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func applyAutoEnhancePreset() {
        guard let proxy = activePhotoProxy, let clipID = selectedClipID else { return }
        if let cached = cachedAutoEnhanceRecipe {
            activePresetBaseRecipe = cached
            photoGrade.applyPresetRecipe(cached, presetID: PhotoPreset.autoEnhanceID, intensity: 1.0)
            photoGradesByClipID[clipID] = photoGrade
            refreshPhotoPreview()
            schedulePersistActiveProject()
            return
        }

        guard !isComputingAutoEnhance else { return }
        isComputingAutoEnhance = true
        let engine = photoEngine
        Task.detached(priority: .userInitiated) { [weak self] in
            let recipe = engine.computeAutoEnhanceRecipe(for: proxy)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isComputingAutoEnhance = false
                guard self.selectedClipID == clipID else { return }
                self.cachedAutoEnhanceRecipe = recipe
                self.activePresetBaseRecipe = recipe
                self.photoGrade.applyPresetRecipe(recipe, presetID: PhotoPreset.autoEnhanceID, intensity: 1.0)
                self.photoGradesByClipID[clipID] = self.photoGrade
                self.refreshPhotoPreview()
                self.schedulePersistActiveProject()
            }
        }
    }

    public func applyPhotoPreset(_ preset: PhotoPreset) {
        activePresetBaseRecipe = preset.recipe
        photoGrade.applyPresetRecipe(preset.recipe, presetID: preset.id, intensity: 1.0)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func updatePresetIntensity(_ intensity: Double) {
        guard let activeID = photoGrade.activePresetID else { return }
        let base = activePresetBaseRecipe ?? resolvePresetRecipe(for: activeID)
        guard let base else { return }
        activePresetBaseRecipe = base
        photoGrade.applyPresetRecipe(base, presetID: activeID, intensity: intensity)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func saveCurrentGradeAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let recipe = PhotoPresetRecipe.from(photoGrade)
        let newPreset = PhotoPreset(
            id: "user.\(UUID().uuidString)",
            name: trimmed,
            subtitle: "自定义",
            isBuiltIn: false,
            recipe: recipe
        )
        userPresets.append(newPreset)
        PhotoPresetStore.saveUserPresets(userPresets)

        activePresetBaseRecipe = recipe
        photoGrade.activePresetID = newPreset.id
        photoGrade.presetIntensity = 1.0
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        schedulePersistActiveProject()
        generatePresetThumbnailsIfNeeded(force: true)
        showToast("已保存预设「\(trimmed)」")
    }

    public func deleteUserPreset(id: String) {
        userPresets.removeAll { $0.id == id }
        PhotoPresetStore.saveUserPresets(userPresets)
        presetThumbnails.removeValue(forKey: id)
        if photoGrade.activePresetID == id {
            photoGrade.activePresetID = nil
            photoGrade.presetIntensity = 1.0
            activePresetBaseRecipe = nil
            if let selectedClipID {
                photoGradesByClipID[selectedClipID] = photoGrade
            }
            schedulePersistActiveProject()
        }
    }

    public func generatePresetThumbnailsIfNeeded(force: Bool = false) {
        Task { [weak self] in
            await self?.generatePresetThumbnailsForCurrentPhoto(force: force)
        }
    }

    public func generatePresetThumbnailsForCurrentPhoto(force: Bool = false) async {
        guard activeAssetType == .photo,
              let proxy = activePhotoProxy,
              let clipID = selectedClipID,
              activePhotoProxyClipID == clipID else { return }

        let crop = photoGrade.crop
        let userIDs = userPresets.map(\.id).joined(separator: ",")
        let sig = "\(clipID.uuidString)|\(photoGrade.rotationQuarterTurns)|\(crop.x)|\(crop.y)|\(crop.width)|\(crop.height)|\(userIDs)"
        if !force && presetThumbnailSignature == sig && presetThumbnailsClipID == clipID && !presetThumbnails.isEmpty {
            return
        }
        presetThumbnailSignature = sig
        if presetThumbnailsClipID != clipID {
            presetThumbnails.removeAll()
        }
        presetThumbnailsClipID = clipID
        presetThumbTask?.cancel()

        let engine = photoEngine
        let rotationTurns = photoGrade.rotationQuarterTurns
        let cropAspect = photoGrade.cropAspect
        let builtIns = builtInPresets
        let customPresets = userPresets
        let existingAuto = cachedAutoEnhanceRecipe

        let worker = Task.detached(priority: .utility) { [weak self] in
            let baseCI = engine.makePresetPreviewBase(from: proxy, maxLongEdge: 140)
            let autoRecipe = existingAuto ?? engine.computeAutoEnhanceRecipe(for: proxy)

            await MainActor.run { [weak self] in
                guard let self,
                      !Task.isCancelled,
                      self.selectedClipID == clipID,
                      self.activePhotoProxyClipID == clipID else { return }
                self.cachedAutoEnhanceRecipe = autoRecipe
                if self.photoGrade.activePresetID == PhotoPreset.autoEnhanceID {
                    self.activePresetBaseRecipe = autoRecipe
                }
            }

            func makeGrade(for recipe: PhotoPresetRecipe, presetID: String?) -> PhotoGradeSettings {
                var g = PhotoGradeSettings(
                    crop: crop,
                    cropAspect: cropAspect,
                    rotationQuarterTurns: rotationTurns
                )
                g.applyPresetRecipe(recipe, presetID: presetID, intensity: 1.0)
                return g
            }

            var jobs: [(id: String, grade: PhotoGradeSettings)] = [
                (PhotoPreset.originalID, makeGrade(for: .identity, presetID: nil)),
                (PhotoPreset.autoEnhanceID, makeGrade(for: autoRecipe, presetID: PhotoPreset.autoEnhanceID))
            ]
            for preset in builtIns {
                jobs.append((preset.id, makeGrade(for: preset.recipe, presetID: preset.id)))
            }
            for preset in customPresets {
                jobs.append((preset.id, makeGrade(for: preset.recipe, presetID: preset.id)))
            }

            for job in jobs {
                if Task.isCancelled { return }
                let cgBox = SendableCGImageBox(image: engine.renderPresetThumbnailCGImage(baseCI: baseCI, grade: job.grade))
                guard let cg = cgBox.image else { continue }
                let uiImage = UIImage(cgImage: cg)
                await MainActor.run { [weak self] in
                    guard let self,
                          !Task.isCancelled,
                          self.selectedClipID == clipID,
                          self.activePhotoProxyClipID == clipID,
                          self.presetThumbnailSignature == sig else { return }
                    self.presetThumbnails[job.id] = uiImage
                }
            }
        }
        presetThumbTask = worker
        await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    public func togglePhotoCropMode(_ enabled: Bool) {
        guard isCroppingPhoto != enabled else { return }
        isCroppingPhoto = enabled
        if enabled {
            isBeforeAfterHeld = false
            isSamplingPointColor = false
            isVisualizingPointColorRange = false
        }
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
        schedulePersistActiveProject()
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
        schedulePersistActiveProject()
    }

    public func updatePhotoCrop(_ rect: NormalizedCropRect) {
        photoGrade.crop = rect
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        schedulePersistActiveProject()
    }

    public func resetPhotoCrop() {
        photoGrade.resetCrop()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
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

    // MARK: - Tone Curve, HSL Color Mixer & Point Color

    public func setGradeSubTab(_ tab: PhotoGradeSubTab) {
        selectedGradeSubTab = tab
        if tab != .mixer {
            var needsRefresh = false
            if isSamplingPointColor {
                isSamplingPointColor = false
            }
            if isVisualizingPointColorRange {
                isVisualizingPointColorRange = false
                needsRefresh = true
            }
            if needsRefresh {
                refreshPhotoPreview()
            }
        }
    }

    public func setGlobalToneCurve(_ curve: ToneCurveSettings) {
        photoGrade.toneCurve = curve
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func setGlobalColorMixer(_ mixer: PhotoColorMixerSettings) {
        photoGrade.colorMixer = mixer
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func setGlobalPointColor(_ pointColor: PhotoPointColorSettings) {
        photoGrade.pointColor = pointColor
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func updateToneCurvePoints(_ points: [ToneCurvePoint], for channel: ToneCurveChannel) {
        photoGrade.toneCurve.setPoints(points, for: channel)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func updateToneCurveRefineSaturation(_ value: Double) {
        photoGrade.toneCurve.refineSaturation = min(max(value, 0.0), 100.0)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func applyToneCurvePreset(_ preset: ToneCurvePreset) {
        photoGrade.toneCurve.applyPreset(preset)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func toggleToneCurveEnabled() {
        photoGrade.toneCurve.isEnabled.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetToneCurve(channel: ToneCurveChannel) {
        photoGrade.toneCurve.reset(channel: channel)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetAllToneCurves() {
        photoGrade.toneCurve.resetAll()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func updateHSL(hue: Double? = nil, saturation: Double? = nil, luminance: Double? = nil) {
        var current = photoGrade.colorMixer[selectedHSLBand]
        if let hue { current.hue = min(max(hue, -100), 100) }
        if let saturation { current.saturation = min(max(saturation, -100), 100) }
        if let luminance { current.luminance = min(max(luminance, -100), 100) }
        photoGrade.colorMixer[selectedHSLBand] = current
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func toggleColorMixerEnabled() {
        photoGrade.colorMixer.isEnabled.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetSelectedHSLBand() {
        photoGrade.colorMixer.reset(band: selectedHSLBand)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetAllColorMixer() {
        photoGrade.colorMixer.resetAll()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func setSamplingPointColor(_ sampling: Bool) {
        isSamplingPointColor = sampling
        if sampling {
            isCroppingPhoto = false
            isPaintingMask = false
            isActivelyBrushingStroke = false
            isBeforeAfterHeld = false
            isVisualizingPointColorRange = false
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
            isMaskOverlayVisible = false
            refreshPhotoPreview()
        }
    }

    @discardableResult
    public func addPointColorSwatch(hsl: PhotoHSLColor) -> Bool {
        isSamplingPointColor = false
        if isEditingPhotoMasks {
            guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return false }
            guard photoGrade.masks[idx].adjustments.pointColor.swatches.count < PhotoPointColorSettings.maxSwatches else {
                showToast("最多支持 8 个点颜色样本")
                return false
            }
            let swatch = PhotoPointColorSwatch(sampledColorHSL: hsl)
            photoGrade.masks[idx].adjustments.pointColor.swatches.append(swatch)
            photoGrade.masks[idx].adjustments.pointColor.isEnabled = true
            selectedMaskPointColorID = swatch.id
            if let selectedClipID {
                photoGradesByClipID[selectedClipID] = photoGrade
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            refreshPhotoPreview()
            schedulePersistActiveProject()
            return true
        }

        guard photoGrade.pointColor.swatches.count < PhotoPointColorSettings.maxSwatches else {
            showToast("最多支持 8 个点颜色样本")
            return false
        }
        let swatch = PhotoPointColorSwatch(sampledColorHSL: hsl)
        photoGrade.pointColor.swatches.append(swatch)
        photoGrade.pointColor.isEnabled = true
        selectedPointColorID = swatch.id
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
        return true
    }

    public func selectPointColorSwatch(id: UUID) {
        guard photoGrade.pointColor.swatches.contains(where: { $0.id == id }) else { return }
        selectedPointColorID = id
        if isVisualizingPointColorRange {
            refreshPhotoPreview()
        }
    }

    public func deletePointColorSwatch(id: UUID) {
        guard let idx = photoGrade.pointColor.swatches.firstIndex(where: { $0.id == id }) else { return }
        photoGrade.pointColor.swatches.remove(at: idx)
        if photoGrade.pointColor.swatches.isEmpty {
            selectedPointColorID = nil
            isVisualizingPointColorRange = false
        } else if selectedPointColorID == id {
            let nextIdx = min(idx, photoGrade.pointColor.swatches.count - 1)
            selectedPointColorID = photoGrade.pointColor.swatches[nextIdx].id
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func updateSelectedPointColor(
        hueShift: Double? = nil,
        saturationShift: Double? = nil,
        luminanceShift: Double? = nil,
        range: Double? = nil
    ) {
        guard let idx = photoGrade.pointColor.swatches.firstIndex(where: { $0.id == selectedPointColorID }) else { return }
        if let hueShift { photoGrade.pointColor.swatches[idx].hueShift = min(max(hueShift, -100), 100) }
        if let saturationShift { photoGrade.pointColor.swatches[idx].saturationShift = min(max(saturationShift, -100), 100) }
        if let luminanceShift { photoGrade.pointColor.swatches[idx].luminanceShift = min(max(luminanceShift, -100), 100) }
        if let range { photoGrade.pointColor.swatches[idx].range = min(max(range, 0), 100) }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func togglePointColorEnabled() {
        photoGrade.pointColor.isEnabled.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func toggleVisualizePointColorRange() {
        isVisualizingPointColorRange.toggle()
        refreshPhotoPreview()
    }

    public func resetAllPointColor() {
        photoGrade.pointColor.resetAll()
        selectedPointColorID = nil
        isVisualizingPointColorRange = false
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    // MARK: - AI Photo Masking & Manual Brush Workflow

    public func setPhotoMaskEditing(_ on: Bool) {
        isEditingPhotoMasks = on
        if on {
            if selectedMaskID == nil || !photoGrade.masks.contains(where: { $0.id == selectedMaskID }) {
                selectedMaskID = photoGrade.masks.first?.id
            }
            let currentSwatches = selectedMaskLayer?.adjustments.pointColor.swatches ?? []
            if selectedMaskPointColorID == nil || !currentSwatches.contains(where: { $0.id == selectedMaskPointColorID }) {
                selectedMaskPointColorID = currentSwatches.first?.id
            }
        } else {
            isPaintingMask = false
            isActivelyBrushingStroke = false
            isSamplingPointColor = false
            isVisualizingPointColorRange = false
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
            isMaskOverlayVisible = false
        }
        refreshPhotoPreview()
    }

    public func setMaskSubTab(_ tab: PhotoGradeSubTab) {
        selectedMaskSubTab = tab
        if tab != .mixer {
            var needsRefresh = false
            if isSamplingPointColor {
                isSamplingPointColor = false
            }
            if isVisualizingPointColorRange {
                isVisualizingPointColorRange = false
                needsRefresh = true
            }
            if needsRefresh {
                refreshPhotoPreview()
            }
        }
    }

    public func addPhotoMask(kind: PhotoMaskKind) {
        guard let proxy = activePhotoProxy,
              let clipID = selectedClipID else { return }

        if kind == .brush {
            let existingSameKind = photoGrade.masks.filter { $0.kind == .brush }.count
            let uniqueName = existingSameKind == 0 ? kind.title : "\(kind.title) \(existingSameKind + 1)"
            let layer = PhotoMaskLayer(kind: .brush, name: uniqueName)
            photoGrade.masks.append(layer)
            photoGradesByClipID[clipID] = photoGrade
            selectedMaskID = layer.id
            selectedMaskPointColorID = nil
            setMaskBrushMode(true)
            schedulePersistActiveProject()
            return
        }

        guard !isGeneratingMask else { return }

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
            self.selectedMaskPointColorID = nil
            self.flashMaskOverlay()
            self.schedulePersistActiveProject()
        }
    }

    public func selectPhotoMask(id: UUID) {
        guard let layer = photoGrade.masks.first(where: { $0.id == id }) else { return }
        selectedMaskID = id
        selectedMaskPointColorID = layer.adjustments.pointColor.swatches.first?.id
        isSamplingPointColor = false
        isVisualizingPointColorRange = false
        if isPaintingMask {
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
            isMaskOverlayVisible = true
            refreshPhotoPreview()
        } else {
            flashMaskOverlay()
        }
    }

    public func toggleSelectedMaskInverted() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].isInverted.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        if isPaintingMask {
            refreshPhotoPreview()
        } else {
            flashMaskOverlay()
        }
        schedulePersistActiveProject()
    }

    public func toggleSelectedMaskEnabled() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].isEnabled.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func deleteSelectedMask() {
        guard let id = selectedMaskID,
              let idx = photoGrade.masks.firstIndex(where: { $0.id == id }) else { return }
        photoGrade.masks.remove(at: idx)
        if photoGrade.masks.isEmpty {
            selectedMaskID = nil
            selectedMaskPointColorID = nil
            isMaskOverlayVisible = false
            isPaintingMask = false
            isActivelyBrushingStroke = false
            isSamplingPointColor = false
            isVisualizingPointColorRange = false
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
        } else {
            let nextIndex = min(idx, photoGrade.masks.count - 1)
            let nextLayer = photoGrade.masks[nextIndex]
            selectedMaskID = nextLayer.id
            selectedMaskPointColorID = nextLayer.adjustments.pointColor.swatches.first?.id
            isSamplingPointColor = false
            isVisualizingPointColorRange = false
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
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
        schedulePersistActiveProject()
    }

    public func resetSelectedMaskAdjustments() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[idx].adjustments = .zero
        selectedMaskPointColorID = nil
        isVisualizingPointColorRange = false
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func setSelectedMaskToneCurve(_ curve: ToneCurveSettings) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        isMaskOverlayVisible = false
        photoGrade.masks[idx].adjustments.toneCurve = curve
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func setSelectedMaskColorMixer(_ mixer: PhotoColorMixerSettings) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        isMaskOverlayVisible = false
        photoGrade.masks[idx].adjustments.colorMixer = mixer
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func setSelectedMaskPointColor(_ pointColor: PhotoPointColorSettings) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        isMaskOverlayVisible = false
        photoGrade.masks[idx].adjustments.pointColor = pointColor
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func selectMaskPointColorSwatch(id: UUID) {
        guard let layer = selectedMaskLayer,
              layer.adjustments.pointColor.swatches.contains(where: { $0.id == id }) else { return }
        selectedMaskPointColorID = id
        if isVisualizingPointColorRange {
            refreshPhotoPreview()
        }
    }

    public func deleteMaskPointColorSwatch(id: UUID) {
        guard let maskIdx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }),
              let idx = photoGrade.masks[maskIdx].adjustments.pointColor.swatches.firstIndex(where: { $0.id == id }) else { return }
        photoGrade.masks[maskIdx].adjustments.pointColor.swatches.remove(at: idx)
        let remaining = photoGrade.masks[maskIdx].adjustments.pointColor.swatches
        if remaining.isEmpty {
            selectedMaskPointColorID = nil
            isVisualizingPointColorRange = false
        } else if selectedMaskPointColorID == id {
            let nextIdx = min(idx, remaining.count - 1)
            selectedMaskPointColorID = remaining[nextIdx].id
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetSelectedMaskPointColor() {
        guard let maskIdx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        photoGrade.masks[maskIdx].adjustments.pointColor.resetAll()
        selectedMaskPointColorID = nil
        isVisualizingPointColorRange = false
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    // MARK: - Dual-Mode Brush Masking

    public func setMaskBrushMode(_ enabled: Bool) {
        if enabled {
            guard selectedMaskLayer != nil else { return }
            isBeforeAfterHeld = false
            isCroppingPhoto = false
            isSamplingPointColor = false
            isVisualizingPointColorRange = false
            isPaintingMask = true
            isActivelyBrushingStroke = false
            maskOverlayHideTask?.cancel()
            maskOverlayHideTask = nil
            isMaskOverlayVisible = true
        } else {
            isPaintingMask = false
            isActivelyBrushingStroke = false
            isMaskOverlayVisible = false
        }
        refreshPhotoPreview()
    }

    public func beginMaskBrushStroke(at point: MaskNormalizedPoint) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }),
              let proxy = activePhotoProxy else { return }

        var seedRGB: [Float]?
        if brushStyle == .smart {
            seedRGB = photoEngine.sampleSeedRGB(at: point, in: proxy)
        }

        let stroke = PhotoMaskStroke(
            mode: brushMode,
            style: brushStyle,
            points: [point],
            radius: brushRadius,
            feather: brushFeather,
            tolerance: brushTolerance,
            seedColorRGB: seedRGB
        )
        photoGrade.masks[idx].strokes.append(stroke)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        isActivelyBrushingStroke = true
        isMaskOverlayVisible = true
        refreshPhotoPreview()
    }

    public func appendMaskBrushPoint(_ point: MaskNormalizedPoint) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }),
              !photoGrade.masks[idx].strokes.isEmpty else { return }

        let lastStrokeIdx = photoGrade.masks[idx].strokes.count - 1
        if let prev = photoGrade.masks[idx].strokes[lastStrokeIdx].points.last {
            let dist = hypot(point.x - prev.x, point.y - prev.y)
            guard dist >= 0.004 else { return }
        }
        photoGrade.masks[idx].strokes[lastStrokeIdx].points.append(point)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func endMaskBrushStroke() {
        guard isActivelyBrushingStroke else { return }
        isActivelyBrushingStroke = false
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func undoLastMaskStroke() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }),
              !photoGrade.masks[idx].strokes.isEmpty else { return }
        photoGrade.masks[idx].strokes.removeLast()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func clearSelectedMaskStrokes() {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }),
              !photoGrade.masks[idx].strokes.isEmpty else { return }
        photoGrade.masks[idx].strokes.removeAll()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func ensurePhotoMasksLoaded() async {
        guard let proxy = activePhotoProxy, let clipID = selectedClipID else { return }
        let neededKinds = Array(Set(photoGrade.masks.map(\.kind))).filter { $0 != .brush && activeMaskImages[$0] == nil }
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
        let showOriginal = isBeforeAfterHeld
        let applyCrop = !isCroppingPhoto

        let isMaskVisualizing = isEditingPhotoMasks &&
            !isPaintingMask &&
            selectedMaskSubTab == .mixer &&
            isVisualizingPointColorRange
        let isGlobalVisualizing = !isEditingPhotoMasks &&
            selectedGradeSubTab == .mixer &&
            isVisualizingPointColorRange
        let visualizeID: UUID? = (!showOriginal && !isCroppingPhoto && (isMaskVisualizing || isGlobalVisualizing))
            ? (isMaskVisualizing ? selectedMaskPointColorID : selectedPointColorID)
            : nil

        let overlayLayerID: UUID? = (
            !showOriginal &&
            !isSamplingPointColor &&
            visualizeID == nil &&
            isEditingPhotoMasks &&
            (isMaskOverlayVisible || isPaintingMask)
        ) ? selectedMaskID : nil

        let request = PhotoRenderRequest(
            generation: targetGeneration,
            clipID: selectedClipID,
            proxy: proxy,
            grade: photoGrade,
            showOriginal: showOriginal,
            applyCrop: applyCrop,
            maskImages: activeMaskImages,
            overlayMaskLayerID: overlayLayerID,
            visualizeRangeSwatchID: visualizeID,
            refineSmartBrushEdges: !isActivelyBrushingStroke
        )
        enqueuePhotoRender(request)
    }

    private func enqueuePhotoRender(_ request: PhotoRenderRequest) {
        pendingPhotoRenderRequest = request
        guard !isPhotoRenderLoopRunning else { return }
        isPhotoRenderLoopRunning = true

        let engine = photoEngine
        let queue = photoRenderQueue

        Task { @MainActor [weak self] in
            while let self, let nextRequest = self.pendingPhotoRenderRequest {
                self.pendingPhotoRenderRequest = nil
                let box: SendableCGImageBox = await withCheckedContinuation { continuation in
                    queue.async {
                        let cg = engine.renderPreviewCGImage(
                            proxy: nextRequest.proxy,
                            grade: nextRequest.grade,
                            showOriginal: nextRequest.showOriginal,
                            applyCrop: nextRequest.applyCrop,
                            maskImages: nextRequest.maskImages,
                            overlayMaskLayerID: nextRequest.overlayMaskLayerID,
                            visualizeRangeSwatchID: nextRequest.visualizeRangeSwatchID,
                            refineSmartBrushEdges: nextRequest.refineSmartBrushEdges
                        )
                        continuation.resume(returning: SendableCGImageBox(image: cg))
                    }
                }
                if let clipID = nextRequest.clipID, self.selectedClipID == clipID, let cg = box.image {
                    let rendered = UIImage(cgImage: cg)
                    self.activePhotoPreviewImage = rendered
                    if !nextRequest.showOriginal &&
                        nextRequest.applyCrop &&
                        nextRequest.overlayMaskLayerID == nil &&
                        nextRequest.visualizeRangeSwatchID == nil {
                        self.storeDevelopPreview(rendered, for: clipID)
                    }
                }
            }
            self?.isPhotoRenderLoopRunning = false
        }
    }

    // MARK: - Export & Photos Save

    public func selectExportPresetKind(_ kind: ExportPresetKind) {
        guard kind != .custom else { return }
        exportConfig = ExportConfiguration.preset(kind)
        photoExportFormat = exportConfig.photoFormat
        exportPreset = exportConfig.videoExportPreset
        exportConfig.save()
    }

    public func updateExportConfig(_ update: (inout ExportConfiguration) -> Void) {
        var next = exportConfig
        update(&next)
        next.presetKind = next.matchedBuiltInPresetKind()
        exportConfig = next
        photoExportFormat = next.photoFormat
        exportPreset = next.videoExportPreset
        next.save()
    }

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

        let configSnapshot = exportConfig
        let baseName = ((selectedMediaItem?.filename ?? "Veyo_Photo") as NSString).deletingPathExtension
        let safeBase = baseName.isEmpty ? "Veyo_Photo" : baseName
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeBase)_Veyo.\(configSnapshot.photoFormat.fileExtension)")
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
                            configuration: configSnapshot,
                            outputURL: outURL,
                            maskImages: maskBox.masks
                        )
                    } else if let sourceURL {
                        return try engine.exportFullResolution(
                            fromURL: sourceURL,
                            grade: snapshotGrade,
                            configuration: configSnapshot,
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
        let snapshotPreset = exportConfig.videoExportPreset
        let snapshotMeta = metadata
        let photoAsset = activePhotoAsset
        let sourceURL = activeSourceURL

        exportTask = Task { [weak self] in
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
                self?.exportedFileURL = resultURL
            } catch is CancellationError {
                self?.exportErrorMessage = "导出已取消。"
            } catch {
                self?.exportErrorMessage = error.localizedDescription
            }
            self?.isExporting = false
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

    // MARK: - Serial Memory-Safe Batch Export (Export Tab)

    public func startBatchExport(itemIDs: [UUID], destination: BatchExportDestination) {
        guard !isBatchExporting, !isExporting else { return }

        if isPlaying {
            pause()
        }
        if let currentID = selectedClipID {
            if activeAssetType == .photo {
                photoGradesByClipID[currentID] = photoGrade
            } else {
                gradesByClipID[currentID] = grade
            }
            flushPendingPersist()
        }

        let itemMap = Dictionary(uniqueKeysWithValues: mediaItems.map { ($0.id, $0) })
        let targets = itemIDs.compactMap { id -> MediaBinItem? in
            guard let item = itemMap[id], item.availability == .available else { return nil }
            return item
        }
        guard !targets.isEmpty else { return }

        batchExportSummary = nil
        batchExportedFileURLs = []
        isShowingBatchShareSheet = false
        cleanupBatchExportTempFiles()

        let batchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VeyoBatchExport_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        batchExportTempDirectory = batchDir

        isBatchExporting = true
        batchExportTotalCount = targets.count
        batchExportCurrentIndex = 1
        batchExportCurrentFilename = targets[0].filename
        batchExportCurrentItemFraction = 0.0

        let configSnapshot = exportConfig
        let photoFormat = configSnapshot.photoFormat
        let videoPreset = configSnapshot.videoExportPreset
        let engine = photoEngine
        let activeRenderer = renderer

        batchExportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var succeededCount = 0
            var failedCount = 0
            var errorNotes: [String] = []
            var shareURLs: [URL] = []
            var wasCancelled = false

            if destination == .photoLibrary {
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    self.isBatchExporting = false
                    self.cleanupBatchExportTempFiles()
                    self.batchExportSummary = BatchExportSummary(
                        destination: destination,
                        succeededCount: 0,
                        failedCount: targets.count,
                        cancelled: false,
                        errorNotes: ["未获得相册写入权限，请在系统设置中开启照片权限。"]
                    )
                    return
                }
            }

            for (offset, item) in targets.enumerated() {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }

                self.batchExportCurrentIndex = offset + 1
                self.batchExportCurrentFilename = item.filename
                self.batchExportCurrentItemFraction = 0.05

                let baseName = (item.filename as NSString).deletingPathExtension
                let safeBase = baseName.isEmpty ? "Veyo_Asset_\(offset + 1)" : baseName

                if item.assetType == .photo {
                    let outURL = batchDir.appendingPathComponent("\(offset + 1)_\(safeBase)_Veyo.\(photoFormat.fileExtension)")
                    let itemGrade = self.effectivePhotoGrade(for: item.id)
                    let isActiveItem = (item.id == self.selectedClipID && self.activeAssetType == .photo)
                    let aiMaskKinds = Array(Set(itemGrade.masks.map(\.kind))).filter { $0 != .brush }

                    var preloadedMaskBox = SendableMaskSetBox(masks: [:], overlay: nil)
                    if isActiveItem {
                        await self.ensurePhotoMasksLoaded()
                        preloadedMaskBox = SendableMaskSetBox(masks: self.activeMaskImages, overlay: nil)
                    }

                    var fetchedDataBox: SendableImageDataBox?
                    if let localID = item.photoLocalIdentifier {
                        fetchedDataBox = await self.fetchPhotoImageData(localIdentifier: localID)
                    }

                    do {
                        let sourceData = fetchedDataBox?.data
                        let sourceURL = item.photoLocalIdentifier == nil ? item.url : nil
                        let fileExt = (item.filename as NSString).pathExtension
                        let tempMaskKey = "batch-\(item.id.uuidString)"
                        let existingMasks = preloadedMaskBox.masks

                        let resultURL: URL = try await Task.detached(priority: .userInitiated) {
                            try autoreleasepool {
                                if let sourceURL, !FileManager.default.fileExists(atPath: sourceURL.path) {
                                    throw PhotoEngineError.unreadableImage(item.filename)
                                }
                                if item.photoLocalIdentifier != nil && sourceData == nil {
                                    throw PhotoEngineError.unreadableImage(item.filename)
                                }

                                var resolvedMasks = existingMasks
                                if !isActiveItem && !aiMaskKinds.isEmpty {
                                    let tempProxy: PhotoProxyPayload
                                    if let sourceData {
                                        tempProxy = try engine.decodeProxy(from: sourceData, filename: item.filename, fileExtension: fileExt)
                                    } else if let sourceURL {
                                        tempProxy = try engine.decodeProxy(from: sourceURL)
                                    } else {
                                        throw PhotoEngineError.unreadableImage(item.filename)
                                    }
                                    for kind in aiMaskKinds {
                                        if let mask = try engine.generateMask(kind: kind, proxy: tempProxy, cacheKey: tempMaskKey) {
                                            resolvedMasks[kind] = mask
                                        }
                                    }
                                }

                                defer {
                                    if !isActiveItem {
                                        engine.removeCachedMasks(cacheKey: tempMaskKey)
                                    }
                                    engine.clearBrushMaskCache()
                                    engine.ciContext.clearCaches()
                                }

                                let exported: PhotoExportResult
                                if let sourceData {
                                    exported = try engine.exportFullResolution(
                                        fromData: sourceData,
                                        filename: item.filename,
                                        fileExtension: fileExt,
                                        grade: itemGrade,
                                        configuration: configSnapshot,
                                        outputURL: outURL,
                                        maskImages: resolvedMasks
                                    )
                                } else if let sourceURL {
                                    exported = try engine.exportFullResolution(
                                        fromURL: sourceURL,
                                        grade: itemGrade,
                                        configuration: configSnapshot,
                                        outputURL: outURL,
                                        maskImages: resolvedMasks
                                    )
                                } else {
                                    throw PhotoEngineError.unreadableImage(item.filename)
                                }
                                return exported.outputURL
                            }
                        }.value

                        fetchedDataBox = nil
                        self.batchExportCurrentItemFraction = 0.90

                        if destination == .photoLibrary {
                            try await PHPhotoLibrary.shared().performChanges {
                                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: resultURL)
                            }
                            try? FileManager.default.removeItem(at: resultURL)
                        } else {
                            shareURLs.append(resultURL)
                        }
                        self.batchExportCurrentItemFraction = 1.0
                        succeededCount += 1
                    } catch is CancellationError {
                        try? FileManager.default.removeItem(at: outURL)
                        wasCancelled = true
                        break
                    } catch {
                        try? FileManager.default.removeItem(at: outURL)
                        failedCount += 1
                        errorNotes.append("\(item.filename)：\(error.localizedDescription)")
                    }
                } else {
                    let outURL = batchDir.appendingPathComponent("\(offset + 1)_\(safeBase)_Veyo.mp4")
                    do {
                        guard let activeRenderer else {
                            throw MobileExportError.invalidSource("视频渲染器未就绪。")
                        }
                        if item.containerKind == .canonCRM {
                            let companion = (item.id == self.selectedClipID && self.crmStatus?.activeProxyFilename != nil)
                                ? self.activeSourceURL
                                : nil
                            if companion == nil {
                                throw MobileExportError.invalidSource("`.CRM` 原始档需先关联伴随代理 MP4。")
                            }
                        }

                        let itemGrade = self.effectiveVideoGrade(for: item.id)
                        let exporter = MobileVideoExporter(renderer: activeRenderer)
                        let exportedURL: URL

                        if let localID = item.photoLocalIdentifier {
                            guard let avAsset = await self.fetchPhotoAVAsset(localIdentifier: localID) else {
                                throw MobileExportError.invalidSource("无法从系统相册读取视频。")
                            }
                            exportedURL = try await exporter.export(
                                asset: avAsset,
                                outputURL: outURL,
                                grade: itemGrade,
                                preset: videoPreset,
                                metadata: item.metadata
                            ) { [weak self] progress in
                                Task { @MainActor [weak self] in
                                    self?.batchExportCurrentItemFraction = progress.fraction * 0.90
                                }
                            }
                        } else {
                            let sourceURL: URL
                            if item.containerKind == .canonCRM,
                               item.id == self.selectedClipID,
                               let proxyURL = self.activeSourceURL {
                                sourceURL = proxyURL
                            } else {
                                sourceURL = item.url
                            }
                            exportedURL = try await exporter.export(
                                sourceURL: sourceURL,
                                outputURL: outURL,
                                grade: itemGrade,
                                preset: videoPreset,
                                metadata: item.metadata
                            ) { [weak self] progress in
                                Task { @MainActor [weak self] in
                                    self?.batchExportCurrentItemFraction = progress.fraction * 0.90
                                }
                            }
                        }

                        activeRenderer.clearFrameAndFlushCache()

                        if destination == .photoLibrary {
                            try await PHPhotoLibrary.shared().performChanges {
                                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: exportedURL)
                            }
                            try? FileManager.default.removeItem(at: exportedURL)
                        } else {
                            shareURLs.append(exportedURL)
                        }
                        self.batchExportCurrentItemFraction = 1.0
                        succeededCount += 1
                    } catch is CancellationError {
                        activeRenderer?.clearFrameAndFlushCache()
                        try? FileManager.default.removeItem(at: outURL)
                        wasCancelled = true
                        break
                    } catch {
                        activeRenderer?.clearFrameAndFlushCache()
                        try? FileManager.default.removeItem(at: outURL)
                        failedCount += 1
                        errorNotes.append("\(item.filename)：\(error.localizedDescription)")
                    }
                }
            }

            self.isBatchExporting = false
            self.batchExportCurrentItemFraction = 0
            self.batchExportTask = nil

            if destination == .shareSheet && !shareURLs.isEmpty && !wasCancelled {
                self.batchExportedFileURLs = shareURLs
                self.isShowingBatchShareSheet = true
            } else if destination == .photoLibrary {
                self.cleanupBatchExportTempFiles()
            }

            let summary = BatchExportSummary(
                destination: destination,
                succeededCount: succeededCount,
                failedCount: failedCount,
                cancelled: wasCancelled,
                errorNotes: errorNotes
            )
            self.batchExportSummary = summary

            if !wasCancelled && failedCount == 0 && succeededCount > 0 {
                self.showToast(destination == .photoLibrary
                    ? "已保存 \(succeededCount) 个素材到系统相册"
                    : "已导出 \(succeededCount) 个素材")
            }
        }
    }

    public func cancelBatchExport() {
        batchExportTask?.cancel()
    }

    public func cleanupBatchExportTempFiles() {
        batchExportedFileURLs.removeAll()
        if let dir = batchExportTempDirectory {
            try? FileManager.default.removeItem(at: dir)
            batchExportTempDirectory = nil
        }
    }
}
