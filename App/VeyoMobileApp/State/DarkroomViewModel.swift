@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import Foundation
import ImageIO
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

private struct SendablePhotoRenderResult: @unchecked Sendable {
    let image: CGImage?
    let cleanImage: CGImage?
    let histogram: PhotoRGBHistogram?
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
    let computeHistogram: Bool
    let showShadowClipping: Bool
    let showHighlightClipping: Bool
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
    public var activePersonFilterName: String? = nil
    public var activePersonFilterAssetIDs: Set<UUID>? = nil
    public var isPortraitQuickPickActive: Bool = false
    public var isPortraitQuickPickScanning: Bool = false
    public var portraitQuickPickScannedCount: Int = 0
    public var portraitQuickPickTotalCount: Int = 0
    public var portraitQuickPickIncludeBackView: Bool = false
    public var portraitQuickPickDetectedIDs: Set<UUID> = []
    private var portraitQuickPickCache: [UUID: QuickPortraitDetectionResult] = [:]
    private var portraitQuickPickTask: Task<Void, Never>?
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
    public var selectedVideoGradeSubTab: VideoGradeSubTab = .basic
    public var selectedVideoCurveChannel: ToneCurveChannel = .rgb
    public var selectedVideoHSLBand: HSLColorBand = .red
    public var selectedVideoPointColorID: UUID?
    public var isSamplingVideoPointColor: Bool = false
    public var isVisualizingVideoPointColorRange: Bool = false
    public var videoSamplingPreviewImage: UIImage?
    public var videoSamplingContentAspect: CGFloat = 16.0 / 9.0
    public var selectedVideoMaskID: UUID?
    public var isVideoMaskOverlayVisible: Bool = false
    public var isGeneratingVideoMask: Bool = false
    public var isTrackingVideoMask: Bool = false
    public var videoMaskTrackingProgress: Double = 0
    public var isDrawingVideoMaskBox: Bool = false
    public var isPaintingVideoMaskBrush: Bool = false
    public var videoMaskBrushRadius: Double = 0.055
    public var videoMaskCanvasAspect: CGFloat = 16.0 / 9.0
    private var videoMaskTrackingTask: Task<Void, Never>?
    public var isBeforeAfterHeld: Bool = false
    public var importedVideoLUTs: [ImportedVideoLUT] = []
    public var activeVideoFilmLookID: UUID? = nil
    public var videoFilmLookIntensity: Double = 0.85
    public var videoFilmLookPreserveBalance: Bool = true
    public var userVideoPresets: [VideoFilmLookPreset] = []
    public var videoFilterThumbnails: [String: UIImage] = [:]
    public var videoFilterThumbnailsClipID: UUID? = nil
    public var activeVideoHistogram: [Float] = []
    public var isVideoHistogramVisible: Bool = UserDefaults.standard.bool(forKey: "veyo.video.histogramVisible")
    public var copiedPhotoGrade: PhotoGradeSettings? = nil
    public var copiedPhotoGradeSourceName: String? = nil
    public var copiedVideoGrade: MobileGradeConfiguration? = nil
    public var copiedVideoGradeSourceName: String? = nil
    public var isVideoSmartGradeSheetPresented: Bool = false
    public var isAnalyzingVideoSmartGrade: Bool = false
    public var videoSmartGradeAnalysis: VideoSmartGradeAnalysis? = nil
    public var videoSmartGradeSelectedProposalID: String? = nil
    public var videoSmartGradeIntensity: Double = 0.80
    public var videoSmartGradePreserveBalance: Bool = true

    // Photo Develop state
    public var photoGrade: PhotoGradeSettings = .default
    public var selectedPhotoParameter: PhotoGradeParameter = .exposure
    public var selectedPhotoLensParameter: PhotoLensParameter = .distortion
    public var selectedPhotoAIDenoiseParameter: PhotoAIDenoiseParameter = .strength
    public var photoNoiseAnalysis: PhotoNoiseAnalysis? = nil
    public var isAnalyzingPhotoNoise: Bool = false
    public var videoNoiseAnalysis: VideoNoiseAnalysis? = nil
    public var isAnalyzingVideoNoise: Bool = false
    public var selectedGradeSubTab: PhotoGradeSubTab = .basic
    public var selectedCurveChannel: ToneCurveChannel = .rgb
    public var selectedHSLBand: HSLColorBand = .red
    public var selectedPointColorID: UUID?
    public var isSamplingPointColor: Bool = false
    public var isVisualizingPointColorRange: Bool = false
    public var isSamplingWhiteBalance: Bool = false
    public var whiteBalanceBoundaryWarning: PhotoWhiteBalanceBoundaryWarning? = nil
    public var activePhotoHistogram: [Float] = []
    public var isPhotoHistogramVisible: Bool = UserDefaults.standard.bool(forKey: "veyo.photo.histogramVisible")
    public var developExperienceMode: DevelopExperienceMode = {
        if let raw = UserDefaults.standard.string(forKey: DevelopExperienceMode.userDefaultsKey),
           let mode = DevelopExperienceMode(rawValue: raw) {
            return mode
        }
        return .colorist
    }()
    public var activePhotoRGBHistogram: PhotoRGBHistogram = .empty
    public var showShadowClippingWarning: Bool = false
    public var showHighlightClippingWarning: Bool = false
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
    public var activeUserPresets: [PhotoPreset] { userPresets.filter { !$0.isDeleted } }
    public var builtInPresets: [PhotoPreset] { PhotoPreset.builtInPresets }
    public var presetThumbnails: [String: UIImage] = [:]
    public var presetThumbnailsClipID: UUID?
    public var cachedAutoEnhanceRecipe: PhotoPresetRecipe?
    public var isComputingAutoEnhance: Bool = false
    public var isSmartEnhanceSheetPresented: Bool = false
    public var isPersonalStyleSheetPresented: Bool = false
    public var videoHighlightsByClipID: [UUID: [VideoHighlightSegment]] = [:]
    public var isSlimmingVideoHighlights: Bool = false
    public var videoSlimmingProgressText: String?
    public var isAnalyzingSmartEnhance: Bool = false
    public var smartEnhanceSession: AutoEnhanceSessionResult?
    public var smartEnhanceSelectedStyleID: String?
    public var smartEnhanceIntensity: Double = 0.90
    public var smartEnhanceThumbnails: [String: UIImage] = [:]
    public var smartEnhanceSceneOverride: AutoEnhanceSceneOverride = .auto

    public var isFullscreenPreviewPresented: Bool = false
    public var isDevelopDrawerExpanded: Bool = false
    private var neighborPreloadTask: Task<Void, Never>?
    private var activeDevelopLoadTask: Task<Void, Never>?

    public var isPlaying: Bool = false
    public var durationSeconds: Double = 0
    public var currentTimeSeconds: Double = 0
    public var isScrubbing: Bool = false
    public var videoTrimFilmstrip: [UIImage] = []
    public var videoTrimFilmstripClipID: UUID?

    public var isImporting: Bool = false
    public var importErrorMessage: String?

    public var isShowingExportSheet: Bool = false
    public var pendingTripPhotoImport: PendingTripPhotoImport? = nil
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

    // Batch Download to Apple Photos state (MediaBin / Screening multi-select)
    public var isBatchDownloadingToPhotos: Bool = false
    public var batchDownloadCurrentIndex: Int = 0
    public var batchDownloadTotalCount: Int = 0
    public var batchDownloadCurrentFilename: String = ""
    private var batchDownloadTask: Task<Void, Never>?

    // P8 Batch AI Retouching state (Screening -> Batch Personal Style AI -> Batch Export)
    public var isBatchAIRetouching: Bool = false
    public var batchAIRetouchCurrentIndex: Int = 0
    public var batchAIRetouchTotalCount: Int = 0
    public var batchAIRetouchStatusText: String = ""
    public var batchAIRetouchCompletedSummary: String?
    private var batchAIRetouchTask: Task<Void, Never>?

    // MARK: - Workspace Multi-Clip Timeline State
    public var workspaceTimeline: WorkspaceTimelineSequence = .empty
    public var selectedWorkspaceClipID: UUID?
    public var selectedWorkspaceAudioClipID: UUID?
    public var selectedWorkspaceTextID: UUID? = nil
    public var isShowingWorkspaceTextSheet: Bool = false
    public var workspacePlayheadSeconds: Double = 0
    public var isWorkspacePlaying: Bool = false
    public var workspaceFilmstrips: [UUID: [UIImage]] = [:]
    public var workspaceActivePhotoImage: UIImage? = nil
    public var workspaceTransitionPreviewImage: UIImage? = nil
    public var workspaceUndoStack: [WorkspaceTimelineSequence] = []
    public var workspaceRedoStack: [WorkspaceTimelineSequence] = []
    public var activeTransitionEditClipID: UUID? = nil
    public var cloudTransitionEntries: [WorkspaceTransitionCatalogEntry] = []
    public var isShowingWorkspaceAddSheet: Bool = false
    public var isReplacingWorkspaceClip: Bool = false
    public var isShowingWorkspaceMusicSheet: Bool = false
    public var isReplacingWorkspaceAudioClip: Bool = false
    public var isShowingWorkspaceBeatSyncSheet: Bool = false
    public var isAnalyzingWorkspaceBeats: Bool = false
    public var workspaceBeatSyncConfig: WorkspaceBeatSyncConfig = .default
    public var workspaceMusicCatalogURL: String = UserDefaults.standard.string(forKey: WorkspaceMusicStorage.catalogURLDefaultsKey) ?? ""
    public var workspaceMusicCatalogTracks: [WorkspaceMusicCatalogEntry] = []
    public var cloudLUTEntries: [VeyoCloudLUTEntry] = []
    public var cloudPresetEntries: [VeyoCloudPresetEntry] = []
    public var cloudSmartTemplates: [VeyoSmartTemplate] = []
    public var isApplyingSmartTemplate: Bool = false
    public var allSmartTemplates: [VeyoSmartTemplate] { VeyoSmartTemplate.builtInTemplates + cloudSmartTemplates }
    public var workspaceMusicCatalogName: String? = nil
    public var isLoadingWorkspaceMusicCatalog: Bool = false
    public var workspaceMusicErrorMessage: String? = nil
    public var downloadingMusicTrackID: String? = nil
    public var downloadingCloudLUTID: String? = nil
    public var isImportingWorkspaceAudio: Bool = false
    public let workspaceAudioPlayback = WorkspaceAudioPlaybackController()
    public let musicLibrary = LocalMusicLibraryStore()
    public var isShowingWorkspaceExportSheet: Bool = false
    public var isExportingWorkspace: Bool = false
    public var workspaceExportProgress: ExportProgress?
    public var workspaceExportedURL: URL?
    public var workspaceExportErrorMessage: String?
    public var workspaceSavedToPhotosSuccess: Bool = false
    public var workspaceExportFilename: String = ""

    private var workspaceDecoder: (any VideoFrameDecoder)?
    private var workspaceDecoderMediaID: UUID?
    private var workspacePlaybackTask: Task<Void, Never>?
    private var workspaceFilmstripTask: Task<Void, Never>?
    private var workspaceExportTask: Task<Void, Never>?
    private var workspaceRenderTask: Task<Void, Never>?
    private var workspacePendingScrubTarget: (seconds: Double, accurate: Bool)?
    private var isWorkspaceRenderLoopRunning: Bool = false
    private var workspaceGradedPhotoCache: [UUID: UIImage] = [:]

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
    @ObservationIgnored private let photoAnalysisQueue = DispatchQueue(label: "com.veyo.mobile.photoAnalysis", qos: .userInitiated)
    @ObservationIgnored private let photoExportQueue = DispatchQueue(label: "com.veyo.mobile.photoExport", qos: .userInitiated, attributes: .concurrent)
    @ObservationIgnored private var photoHistogramTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
    private var preEyedropperTemperature: Double = 0
    private var preEyedropperTint: Double = 0
    @ObservationIgnored private var whiteBalanceBaseCGImage: CGImage?
    @ObservationIgnored private var whiteBalanceSolveTask: Task<Void, Never>?
    @ObservationIgnored private var whiteBalanceAutoTask: Task<Void, Never>?
    private var activePresetBaseRecipe: PhotoPresetRecipe?
    private var presetThumbTask: Task<Void, Never>?
    private var smartEnhanceTask: Task<Void, Never>?
    private var smartEnhanceThumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceActivePhotoMediaID: UUID? = nil
    @ObservationIgnored private var workspacePrewarmTask: Task<Void, Never>? = nil
    private var smartEnhanceOriginalAnalysis: PhotoAnalysisProfile?
    private var smartEnhanceBaselineGrade: PhotoGradeSettings?
    private var smartEnhanceBaselineBaseRecipe: PhotoPresetRecipe?
    private var smartEnhanceDidCommit: Bool = false
    private var smartEnhanceClipID: UUID?
    private var videoFilmLookBaselineGrade: MobileGradeConfiguration?
    private var videoFilterThumbTask: Task<Void, Never>?
    private var videoFilterThumbSignature: String?
    private var videoHistogramTask: Task<Void, Never>?
    private var videoSmartGradeTask: Task<Void, Never>?
    private var videoSmartGradeBaselineGrade: MobileGradeConfiguration?
    private var videoSmartGradeClipID: UUID?
    private var videoSmartGradeDidCommit: Bool = false
    private var transitionEditSnapshotTimeline: WorkspaceTimelineSequence? = nil
    private var workspaceTransitionPreviewTask: Task<Void, Never>? = nil
    private var workspaceBoundaryCGImageCache: [String: CGImage] = [:]
    private var trimFilmstripTask: Task<Void, Never>?
    private var presetThumbnailSignature: String?
    private var photoRenderGeneration: Int = 0
    private var savedResumeTimeByClipID: [UUID: Double] = [:]
    private var displayLink: CADisplayLink?
    private var exportTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var reachabilityPollingTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored let lanSync = MobileLANSyncManager()
    public let aiGovernance = PersonalAIGovernanceManager()
    public let djiBluetooth = DJIBluetoothService()
    public let djiWiFi = DJIWiFiMediaService()
    public var isShowingDJICameraHub: Bool = false
    @ObservationIgnored private var isApplyingRemoteSync: Bool = false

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
        self.userVideoPresets = VideoPresetStore.loadUserPresets()
        refreshProjectsList()
        lanSync.onProjectsDidUpdate = { [weak self] in
            self?.handleRemoteProjectsDidUpdate()
        }
        lanSync.onPresetsDidUpdate = { [weak self] in
            self?.reloadUserPresets()
        }
        lanSync.onPersonalModelsDidUpdate = { [weak self] in
            self?.aiGovernance.reloadPersonalModels()
        }
        lanSync.start()
        djiBluetooth.startPassiveProximityWatch()
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    private func handleMemoryWarning() {
        let keepID = selectedClipID
        for key in Array(developPreviewCache.keys) where key != keepID {
            developPreviewCache.removeValue(forKey: key)
        }
        presetThumbnails.removeAll()
        presetThumbnailSignature = nil
        if !isSmartEnhanceSheetPresented {
            smartEnhanceThumbnails.removeAll()
        }
        photoEngine.clearTransientCaches()
    }

    /// Live-reloads ratings and grades into the currently open project when Mac pushes a real-time sync update.
    /// Works seamlessly even when USB originals are currently offline.
    public func handleRemoteProjectsDidUpdate() {
        refreshProjectsList()
        guard let currentID = activeProject?.id,
              let latest = projects.first(where: { $0.id == currentID }) else {
            return
        }

        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = false }

        let entryByID = Dictionary(uniqueKeysWithValues: latest.entries.map { ($0.id, $0) })
        var activePhotoChanged = false
        var activeVideoChanged = false

        for idx in mediaItems.indices {
            let id = mediaItems[idx].id
            guard let entry = entryByID[id] else { continue }
            if mediaItems[idx].rating != entry.rating {
                mediaItems[idx].rating = entry.rating
            }
            if entry.assetType == .photo, let incomingPhotoGrade = entry.photoGrade {
                if photoGradesByClipID[id] != incomingPhotoGrade {
                    photoGradesByClipID[id] = incomingPhotoGrade
                    if id == selectedClipID {
                        photoGrade = incomingPhotoGrade
                        activePhotoChanged = true
                    }
                }
            } else if entry.assetType == .video {
                if gradesByClipID[id] != entry.grade {
                    gradesByClipID[id] = entry.grade
                    if id == selectedClipID {
                        grade = entry.grade
                        activeVideoChanged = true
                    }
                }
            }
        }

        activeProject = latest
        if activePhotoChanged {
            refreshPhotoPreview()
        }
        if activeVideoChanged {
            grade = gradesByClipID[selectedClipID ?? UUID()] ?? grade
        }
    }

    public var hasPlayableVideo: Bool {
        activeDecoder?.canPlayFrames == true && activeClipAvailability == .available
    }

    public var canExport: Bool {
        if activeTab == .workspace {
            return !workspaceTimeline.clips.isEmpty && !isExportingWorkspace
        }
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
        var base = mediaItems
        if let allowedIDs = activePersonFilterAssetIDs {
            base = base.filter { allowedIDs.contains($0.id) }
        }
        if isPortraitQuickPickActive {
            base = base.filter { $0.assetType == .photo && portraitQuickPickDetectedIDs.contains($0.id) }
        }
        return base.filteredAndSorted(by: filterState)
    }

    public func applyPersonFilter(name: String, assetIDs: Set<UUID>) {
        activePersonFilterName = name
        activePersonFilterAssetIDs = assetIDs
    }

    public func clearPersonFilter() {
        activePersonFilterName = nil
        activePersonFilterAssetIDs = nil
    }

    public func togglePortraitQuickPick() {
        if isPortraitQuickPickActive {
            clearPortraitQuickPick()
        } else {
            isPortraitQuickPickActive = true
            runPortraitQuickPickScan(forceRescan: false)
        }
    }

    public func clearPortraitQuickPick() {
        portraitQuickPickTask?.cancel()
        portraitQuickPickTask = nil
        isPortraitQuickPickActive = false
        isPortraitQuickPickScanning = false
        portraitQuickPickScannedCount = 0
        portraitQuickPickTotalCount = 0
    }

    public func setPortraitQuickPickIncludeBackView(_ include: Bool) {
        guard portraitQuickPickIncludeBackView != include else { return }
        portraitQuickPickIncludeBackView = include
        if isPortraitQuickPickActive {
            runPortraitQuickPickScan(forceRescan: include)
        }
    }

    public var totalPhotoCount: Int {
        mediaItems.filter { $0.assetType == .photo }.count
    }

    public var portraitThumbnailsLoadedCount: Int {
        portraitQuickPickDetectedIDs.filter { thumbnails[$0] != nil }.count
    }

    public var isAnyImportInProgress: Bool {
        isImporting || isScanningFolder
    }

    private func prioritizePortraitThumbnails() {
        guard isPortraitQuickPickActive, !portraitQuickPickDetectedIDs.isEmpty else { return }
        let portraitIDsNeedingWork = mediaItems
            .filter { item in
                portraitQuickPickDetectedIDs.contains(item.id)
                    && item.availability == .available
                    && (thumbnails[item.id] == nil || (item.photoLocalIdentifier == nil && photoSpecByClipID[item.id] == nil))
            }
            .map(\.id)
        let otherIDsNeedingWork = mediaItems
            .filter { item in
                !portraitQuickPickDetectedIDs.contains(item.id)
                    && item.availability == .available
                    && (thumbnails[item.id] == nil || (item.assetType == .photo && item.photoLocalIdentifier == nil && photoSpecByClipID[item.id] == nil) || (item.assetType == .video && item.metadata == nil))
            }
            .map(\.id)
        let ordered = portraitIDsNeedingWork + otherIDsNeedingWork
        guard !ordered.isEmpty else { return }
        enqueueMetadataAndThumbnails(for: ordered, preemptExisting: !portraitIDsNeedingWork.isEmpty)
    }

    private struct PortraitQuickPickJob: Sendable {
        let id: UUID
        let url: URL
        let photoLocalIdentifier: String?
        let cachedThumbnail: SendableUIImageBox?
    }

    private struct PortraitQuickPickOutcome: Sendable {
        let id: UUID
        let result: QuickPortraitDetectionResult
        let previewThumbnail: SendableUIImageBox?
    }

    public func runPortraitQuickPickScan(forceRescan: Bool = false) {
        guard let projectID = activeProject?.id else { return }
        portraitQuickPickTask?.cancel()

        let photoItems = mediaItems.filter { $0.assetType == .photo && $0.availability == .available }
        guard !photoItems.isEmpty else {
            portraitQuickPickDetectedIDs = []
            isPortraitQuickPickScanning = false
            portraitQuickPickScannedCount = 0
            portraitQuickPickTotalCount = 0
            return
        }

        let includeBackView = portraitQuickPickIncludeBackView
        var initialMatches: Set<UUID> = []
        var jobs: [PortraitQuickPickJob] = []
        jobs.reserveCapacity(photoItems.count)

        for item in photoItems {
            if !forceRescan, let cached = portraitQuickPickCache[item.id] {
                if cached.isPortrait && (includeBackView || cached.faceCount > 0) {
                    initialMatches.insert(item.id)
                }
                continue
            }
            let thumbBox: SendableUIImageBox? = thumbnails[item.id].map { SendableUIImageBox(image: $0) }
            jobs.append(PortraitQuickPickJob(
                id: item.id,
                url: item.url,
                photoLocalIdentifier: item.photoLocalIdentifier,
                cachedThumbnail: thumbBox
            ))
        }

        portraitQuickPickDetectedIDs = initialMatches
        let alreadyDone = photoItems.count - jobs.count
        portraitQuickPickScannedCount = alreadyDone
        portraitQuickPickTotalCount = photoItems.count

        if !initialMatches.isEmpty {
            prioritizePortraitThumbnails()
        }

        if jobs.isEmpty {
            isPortraitQuickPickScanning = false
            showToast(initialMatches.isEmpty ? "当前相册未检测到明显人像" : "人像特挑：已筛选出 \(initialMatches.count) 张人像")
            return
        }

        isPortraitQuickPickScanning = true
        portraitQuickPickTask = Task {
            let photoIDs = jobs.compactMap(\.photoLocalIdentifier)
            let cachingManagerBox = SendablePHCachingManagerBox(manager: PHCachingImageManager())
            let targetSize = CGSize(width: 640, height: 640)
            let phAssetsByLocalID: [String: SendablePHAssetBox]
            if !photoIDs.isEmpty {
                phAssetsByLocalID = await Task.detached(priority: .userInitiated) {
                    let fetched = PHAsset.fetchAssets(withLocalIdentifiers: photoIDs, options: nil)
                    var map: [String: SendablePHAssetBox] = [:]
                    map.reserveCapacity(fetched.count)
                    var allAssets: [PHAsset] = []
                    allAssets.reserveCapacity(fetched.count)
                    fetched.enumerateObjects { asset, _, _ in
                        map[asset.localIdentifier] = SendablePHAssetBox(asset: asset)
                        allAssets.append(asset)
                    }
                    let opts = PHImageRequestOptions()
                    opts.deliveryMode = .fastFormat
                    opts.resizeMode = .fast
                    opts.isNetworkAccessAllowed = true
                    cachingManagerBox.manager.startCachingImages(for: allAssets, targetSize: targetSize, contentMode: .aspectFit, options: opts)
                    return map
                }.value
            } else {
                phAssetsByLocalID = [:]
            }
            defer {
                if !phAssetsByLocalID.isEmpty {
                    cachingManagerBox.manager.stopCachingImagesForAllAssets()
                }
            }

            let engine = PhotoFocusCullingEngine()
            let maxConcurrency = 4
            let flushBatchSize = 8
            var pendingOutcomes: [PortraitQuickPickOutcome] = []
            pendingOutcomes.reserveCapacity(flushBatchSize)

            @MainActor func flushBatch() {
                guard !pendingOutcomes.isEmpty else { return }
                for outcome in pendingOutcomes {
                    let id = outcome.id
                    let res = outcome.result
                    portraitQuickPickCache[id] = res
                    if res.isPortrait && (includeBackView || res.faceCount > 0) {
                        portraitQuickPickDetectedIDs.insert(id)
                        if let thumb = outcome.previewThumbnail?.image, thumbnails[id] == nil {
                            thumbnails[id] = thumb
                        }
                    } else {
                        portraitQuickPickDetectedIDs.remove(id)
                    }
                }
                portraitQuickPickScannedCount += pendingOutcomes.count
                pendingOutcomes.removeAll(keepingCapacity: true)
            }

            var nextIdx = 0
            await withTaskGroup(of: PortraitQuickPickOutcome?.self) { group in
                @MainActor func enqueueOne() {
                    guard nextIdx < jobs.count else { return }
                    let job = jobs[nextIdx]
                    nextIdx += 1
                    let phAssetBox = job.photoLocalIdentifier.flatMap { phAssetsByLocalID[$0] }

                    group.addTask(priority: .userInitiated) { [job, phAssetBox, cachingManagerBox, targetSize, engine, includeBackView, projectID] in
                        guard !Task.isCancelled else { return nil }
                        let cgImage: CGImage?
                        if let cachedCG = job.cachedThumbnail?.image?.cgImage,
                           max(cachedCG.width, cachedCG.height) >= 280 {
                            cgImage = cachedCG
                        } else if let phAssetBox {
                            cgImage = await Self.requestQuickPortraitCGImage(
                                for: phAssetBox.asset,
                                manager: cachingManagerBox.manager,
                                targetSize: targetSize
                            )
                        } else {
                            cgImage = Self.loadQuickPortraitCGImageFromFile(url: job.url, maxPixelSize: 640)
                        }

                        guard let cgImage else {
                            return PortraitQuickPickOutcome(
                                id: job.id,
                                result: QuickPortraitDetectionResult(isPortrait: false, faceCount: 0, largestFaceAreaRatio: 0, hasHumanBody: false),
                                previewThumbnail: nil
                            )
                        }
                        let res = engine.quickDetectPortrait(
                            cgImage: cgImage,
                            ignoreTinyPassersby: true,
                            includeBackViewHumans: includeBackView
                        )
                        // Immediately materialize & persist thumbnail for newly found portraits (zero duplicate decode).
                        var thumbBox: SendableUIImageBox?
                        if res.isPortrait && (includeBackView || res.faceCount > 0) && job.cachedThumbnail == nil {
                            let img = UIImage(cgImage: cgImage)
                            ProjectStore.saveThumbnail(img, projectID: projectID, entryID: job.id)
                            thumbBox = SendableUIImageBox(image: img)
                        }
                        return PortraitQuickPickOutcome(id: job.id, result: res, previewThumbnail: thumbBox)
                    }
                }

                for _ in 0..<min(maxConcurrency, jobs.count) {
                    enqueueOne()
                }

                for await outcome in group {
                    if Task.isCancelled || activeProject?.id != projectID || !isPortraitQuickPickActive {
                        group.cancelAll()
                        break
                    }
                    if let outcome {
                        pendingOutcomes.append(outcome)
                        if pendingOutcomes.count >= flushBatchSize {
                            flushBatch()
                        }
                    }
                    enqueueOne()
                }
            }

            flushBatch()
            guard !Task.isCancelled, activeProject?.id == projectID else { return }
            isPortraitQuickPickScanning = false
            prioritizePortraitThumbnails()
            let count = portraitQuickPickDetectedIDs.count
            showToast(count == 0 ? "当前相册未检测到明显人像" : "人像特挑完成：共挑出 \(count) 张人像照片")
        }
    }

    nonisolated private static func requestQuickPortraitCGImage(
        for phAsset: PHAsset,
        manager: PHCachingImageManager,
        targetSize: CGSize
    ) async -> CGImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast

        let box = await withCheckedContinuation { (continuation: CheckedContinuation<SendableCGImageBox, Never>) in
            manager.requestImage(
                for: phAsset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                continuation.resume(returning: SendableCGImageBox(image: image?.cgImage))
            }
        }
        return box.image
    }

    nonisolated private static func loadQuickPortraitCGImageFromFile(url: URL, maxPixelSize: Int) -> CGImage? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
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

    public var batchDownloadOverallProgress: Double {
        guard batchDownloadTotalCount > 0 else { return 0 }
        return min(max(Double(batchDownloadCurrentIndex) / Double(batchDownloadTotalCount), 0), 1)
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

    public var activePhotoLensMetadata: PhotoLensMetadata {
        activePhotoProxy?.lensMetadata ?? .empty
    }

    public var resolvedActiveLensProfile: ResolvedLensProfile {
        PhotoLensProfileDatabase.resolve(
            metadata: activePhotoLensMetadata,
            selectedProfileID: photoGrade.lensCorrection.selectedProfileID
        )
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

    public var activeProjectWorkflowMode: ProjectWorkflowMode {
        activeProject?.workflowMode ?? .video
    }

    public var availableWorkspaceTabs: [WorkspaceTab] {
        switch activeProjectWorkflowMode {
        case .photo:
            return [.screening, .mediaBin, .develop, .export]
        case .video:
            return WorkspaceTab.allCases
        }
    }

    public func createAndOpenProject(name: String, workflowMode: ProjectWorkflowMode = .video) {
        guard let created = ProjectStore.createProject(name: name, workflowMode: workflowMode) else { return }
        refreshProjectsList()
        openProject(created)
    }

    public func setProjectWorkflowMode(id: UUID, mode: ProjectWorkflowMode) {
        guard let updated = ProjectStore.updateProjectWorkflowMode(id: id, mode: mode) else { return }
        if activeProject?.id == id {
            activeProject = updated
            if mode == .photo && activeTab == .workspace {
                switchTab(to: .mediaBin)
            }
        }
        refreshProjectsList()
        showToast("已切换为\(mode.displayName)")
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

    // MARK: - Built-In Camera Album Integration & Pre-Warmed Controller

    @ObservationIgnored private var _cameraController: VeyoCameraController?

    public var cameraController: VeyoCameraController {
        if let existing = _cameraController {
            return existing
        }
        let created = VeyoCameraController(photoEngine: photoEngine)
        _cameraController = created
        return created
    }

    /// Quietly pre-configures the camera session graph while idle (does NOT start capture / no green dot).
    public func prewarmCameraIfAuthorized() {
        cameraController.prewarmSessionIfAuthorized()
    }

    public var photoWorkflowProjects: [VeyoProject] {
        projects.filter { $0.workflowMode == .photo }
    }

    public func ensureDefaultCameraProject() -> VeyoProject {
        if let existing = projects.first(where: { $0.workflowMode == .photo && $0.name == "微影相机" }) {
            return existing
        }
        if let created = ProjectStore.createProject(name: "微影相机", workflowMode: .photo) {
            refreshProjectsList()
            return created
        }
        if let fallback = projects.first(where: { $0.workflowMode == .photo }) {
            return fallback
        }
        let emergency = VeyoProject(name: "微影相机", workflowMode: .photo)
        ProjectStore.saveProject(emergency)
        refreshProjectsList()
        return emergency
    }

    @discardableResult
    public func recordCameraCapture(
        projectID: UUID,
        localIdentifier: String,
        filename: String,
        photoGrade: PhotoGradeSettings,
        thumbnail: UIImage?,
        specBadge: String?
    ) -> UUID? {
        var targetProject: VeyoProject?
        if let current = activeProject, current.id == projectID {
            targetProject = buildUpdatedProjectSnapshot() ?? current
        } else {
            targetProject = ProjectStore.loadProjects().first(where: { $0.id == projectID })
                ?? projects.first(where: { $0.id == projectID })
        }
        guard var project = targetProject else { return nil }

        let now = Date()
        let isEdited = photoGrade.isEdited
        let entry = ProjectMediaEntry(
            assetType: .photo,
            source: .photoLibrary(localIdentifier: localIdentifier, filename: filename),
            captureDate: now,
            importedDate: now,
            rating: 0,
            grade: .default,
            photoGrade: photoGrade,
            editedAt: isEdited ? now : nil,
            ratingUpdatedAt: nil,
            gradeUpdatedAt: isEdited ? now : nil,
            lastModifiedByDeviceID: isEdited ? lanSync.deviceID : nil,
            lastPlayheadSeconds: 0,
            cachedDurationSeconds: nil,
            cachedSpecBadge: specBadge
        )

        project.entries.insert(entry, at: 0)
        project.coverEntryID = entry.id
        project.updatedAt = now

        if let thumbnail {
            ProjectStore.saveThumbnail(thumbnail, projectID: projectID, entryID: entry.id)
        }
        ProjectStore.saveProject(project)
        lanSync.scheduleSilentAutoPush(project: project)

        if activeProject?.id == projectID {
            activeProject = project
            let virtualURL = URL(fileURLWithPath: "/photos/\(localIdentifier)/\(filename)")
            let formatBadge = specBadge ?? PhotoSupportedFormats.formatBadge(
                forFileExtension: (filename as NSString).pathExtension
            )
            let binItem = MediaBinItem(
                id: entry.id,
                url: virtualURL,
                filename: filename,
                containerKind: .standardVideo,
                assetType: .photo,
                captureDate: now,
                importedDate: now,
                rating: 0,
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
            )
            mediaItems.insert(binItem, at: 0)
            photoGradesByClipID[entry.id] = photoGrade
            if let specBadge {
                photoSpecByClipID[entry.id] = specBadge
            }
            if let thumbnail {
                thumbnails[entry.id] = thumbnail
            }
        }

        refreshProjectsList()
        return entry.id
    }

    public func openCapturedPhotoInDarkroom(projectID: UUID, entryID: UUID) async {
        if activeProject?.id != projectID {
            let target = projects.first(where: { $0.id == projectID })
                ?? ProjectStore.loadProjects().first(where: { $0.id == projectID })
            guard let target else { return }
            openProject(target)
        }
        if let item = mediaItems.first(where: { $0.id == entryID }) {
            await selectAndDevelop(item: item)
        }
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
        activePersonFilterName = nil
        activePersonFilterAssetIDs = nil
        clearPortraitQuickPick()
        portraitQuickPickCache.removeAll()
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
        workspaceTimeline = loadedProject.workspaceTimeline
        selectedWorkspaceClipID = loadedProject.workspaceTimeline.clips.first?.id
        workspacePlayheadSeconds = 0
        workspaceUndoStack = []
        workspaceRedoStack = []
        workspaceFilmstrips = [:]
        workspaceActivePhotoImage = nil
        workspaceGradedPhotoCache = [:]
        workspaceExportFilename = "\(loadedProject.name)_Final"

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

        if activeAssetType == .photo {
            captureCurrentPhotoStyleSampleIfEligible(clipID: selectedClipID)
        }
        aiGovernance.setDevelopMonitoringActive(false)
        stopPlaybackLoop()
        reachabilityPollingTask?.cancel()
        reachabilityPollingTask = nil
        probeTask?.cancel()
        probeTask = nil
        neighborPreloadTask?.cancel()
        neighborPreloadTask = nil
        videoFilterThumbTask?.cancel()
        videoFilterThumbTask = nil
        videoHistogramTask?.cancel()
        videoHistogramTask = nil
        activeDevelopLoadTask?.cancel()
        activeDevelopLoadTask = nil
        photoHistogramTask?.cancel()
        photoHistogramTask = nil
        smartEnhanceTask?.cancel()
        smartEnhanceTask = nil
        smartEnhanceThumbnailTask?.cancel()
        smartEnhanceThumbnailTask = nil
        presetThumbTask?.cancel()
        presetThumbTask = nil
        photoEngine.clearTransientCaches()
        photoNoiseAnalysis = nil
        isAnalyzingPhotoNoise = false
        videoNoiseAnalysis = nil
        isAnalyzingVideoNoise = false
        trimFilmstripTask?.cancel()
        trimFilmstripTask = nil
        videoTrimFilmstrip.removeAll()
        videoTrimFilmstripClipID = nil
        exportTask?.cancel()
        exportTask = nil
        batchExportTask?.cancel()
        batchExportTask = nil
        isBatchExporting = false
        batchExportSummary = nil
        isShowingBatchShareSheet = false
        cleanupBatchExportTempFiles()
        batchDownloadTask?.cancel()
        batchDownloadTask = nil
        isBatchDownloadingToPhotos = false
        batchDownloadCurrentIndex = 0
        batchDownloadTotalCount = 0
        batchDownloadCurrentFilename = ""

        pauseWorkspacePlayback()
        workspaceFilmstripTask?.cancel()
        workspaceFilmstripTask = nil
        workspaceRenderTask?.cancel()
        workspaceRenderTask = nil
        workspaceExportTask?.cancel()
        workspaceExportTask = nil
        workspaceDecoder?.close()
        workspaceDecoder = nil
        workspaceDecoderMediaID = nil
        workspaceTimeline = .empty
        selectedWorkspaceClipID = nil
        activePersonFilterName = nil
        activePersonFilterAssetIDs = nil
        clearPortraitQuickPick()
        portraitQuickPickCache.removeAll()
        workspacePlayheadSeconds = 0
        workspaceUndoStack = []
        workspaceRedoStack = []
        workspaceFilmstrips = [:]
        workspaceActivePhotoImage = nil
        workspaceTransitionPreviewImage = nil
        workspaceTransitionPreviewTask?.cancel()
        workspaceTransitionPreviewTask = nil
        workspaceBoundaryCGImageCache.removeAll()
        workspaceGradedPhotoCache = [:]
        workspacePendingScrubTarget = nil
        isWorkspaceRenderLoopRunning = false
        isShowingWorkspaceAddSheet = false
        isReplacingWorkspaceClip = false
        isShowingWorkspaceExportSheet = false
        isExportingWorkspace = false
        workspaceExportProgress = nil
        workspaceExportErrorMessage = nil
        workspaceSavedToPhotosSuccess = false
        workspaceExportFilename = ""
        if let oldWorkspaceExport = workspaceExportedURL {
            try? FileManager.default.removeItem(at: oldWorkspaceExport)
            workspaceExportedURL = nil
        }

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
        resetSmartEnhanceState(revertIfNeeded: false)
        resetVideoSmartGradeState(revertIfNeeded: false)
        activeVideoFilmLookID = nil
        videoFilmLookBaselineGrade = nil
        videoFilterThumbnails.removeAll()
        videoFilterThumbnailsClipID = nil
        videoFilterThumbSignature = nil
        activeVideoHistogram = []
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
        clearWhiteBalanceEyedropperState()
        selectedPointColorID = nil
        selectedMaskPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        selectedVideoPointColorID = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        resetVideoMaskInteractionState(clearTextures: true)
        activePhotoHistogram = []
        activePhotoRGBHistogram = .empty
        showShadowClippingWarning = false
        showHighlightClippingWarning = false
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
        syncOrientationLock()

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
        let previousByID = Dictionary(uniqueKeysWithValues: project.entries.map { ($0.id, $0) })

        var entries: [ProjectMediaEntry] = []
        entries.reserveCapacity(mediaItems.count)
        var anyEditChanged = false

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

            let now = Date()
            let prev = previousByID[item.id]
            let didRatingChange: Bool = {
                guard let prev else { return item.rating > 0 }
                return prev.rating != item.rating
            }()
            let didGradeChange: Bool = {
                guard let prev else {
                    return item.assetType == .photo ? (entryPhotoGrade?.isEdited ?? false) : entryGrade.isEdited
                }
                if item.assetType == .photo {
                    return prev.photoGrade != entryPhotoGrade
                } else {
                    return prev.grade != entryGrade
                }
            }()
            let didEditChange = didRatingChange || didGradeChange
            if didEditChange {
                anyEditChanged = true
            }
            let entryRatingUpdatedAt: Date? = didRatingChange ? now : prev?.ratingUpdatedAt
            let entryGradeUpdatedAt: Date? = didGradeChange ? now : prev?.gradeUpdatedAt
            let entryEditedAt: Date? = didEditChange ? now : prev?.editedAt
            let entryModifiedBy: String? = didEditChange ? lanSync.deviceID : prev?.lastModifiedByDeviceID

            entries.append(ProjectMediaEntry(
                id: item.id,
                assetType: item.assetType,
                source: source,
                captureDate: item.captureDate,
                importedDate: item.importedDate,
                rating: item.rating,
                grade: entryGrade,
                photoGrade: entryPhotoGrade,
                editedAt: entryEditedAt,
                ratingUpdatedAt: entryRatingUpdatedAt,
                gradeUpdatedAt: entryGradeUpdatedAt,
                lastModifiedByDeviceID: entryModifiedBy,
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
        project.workspaceTimeline = workspaceTimeline
        project.updatedAt = Date()
        activeProject = project
        if anyEditChanged && !isApplyingRemoteSync {
            lanSync.scheduleSilentAutoPush(project: project)
        }
        return project
    }

    public func switchTab(to tab: WorkspaceTab) {
        if tab == .workspace && activeProjectWorkflowMode == .photo {
            return
        }
        guard activeTab != tab else { return }
        let wasTimelinePreviewTab = (activeTab == .workspace) || (activeTab == .export && activeProjectWorkflowMode == .video)
        if wasTimelinePreviewTab && tab != activeTab {
            pauseWorkspacePlayback()
            workspaceRenderTask?.cancel()
            workspaceRenderTask = nil
            isWorkspaceRenderLoopRunning = false
            workspacePendingScrubTarget = nil
            flushPendingPersist()
        }
        if tab != .develop {
            if isFullscreenPreviewPresented {
                exitFullscreenPreview()
            }
            if isPlaying {
                pause()
            }
            if isSamplingWhiteBalance {
                cancelWhiteBalanceEyedropper(restoreSnapshot: true)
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
            resetVideoMaskInteractionState(clearTextures: false)
            if let id = selectedClipID {
                if activeAssetType == .video {
                    gradesByClipID[id] = grade
                } else if activeAssetType == .photo {
                    captureCurrentPhotoStyleSampleIfEligible(clipID: id)
                }
            }
            neighborPreloadTask?.cancel()
            neighborPreloadTask = nil
            activeDevelopLoadTask?.cancel()
            activeDevelopLoadTask = nil
            presetThumbTask?.cancel()
            presetThumbTask = nil
            resetSmartEnhanceState(revertIfNeeded: true)
            resetVideoSmartGradeState(revertIfNeeded: true)
            developPreviewCache.removeAll()
            isTransitioningVideoFrame = false
            flushPendingPersist()
        }
        activeTab = tab
        aiGovernance.setDevelopMonitoringActive(tab == .develop)
        syncOrientationLock()
        if tab == .workspace || (tab == .export && activeProjectWorkflowMode == .video) {
            prepareWorkspaceOnEnter()
        } else if tab == .develop {
            if activeAssetType == .video, selectedClipID != nil, let decoder = activeDecoder, decoder.canPlayFrames {
                renderer?.updateOrientation(decoder.orientation)
                renderer?.updateGrade(grade)
                renderer?.updateBypassGrading(false)
                pullFrameNow()
            }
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
        if isSamplingWhiteBalance {
            cancelWhiteBalanceEyedropper(restoreSnapshot: true)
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
        resetVideoMaskInteractionState(clearTextures: false)
        isFullscreenPreviewPresented = true
        syncOrientationLock()
    }

    public func exitFullscreenPreview() {
        isFullscreenPreviewPresented = false
        syncOrientationLock()
    }

    public func syncOrientationLock() {
        let allowLandscape = isFullscreenPreviewPresented
            || (activeProject != nil && (activeTab == .screening || activeTab == .develop || activeTab == .workspace || activeTab == .export))
        OrientationManager.shared.setAllowLandscape(allowLandscape)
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
        if !expanded {
            if isCroppingPhoto {
                togglePhotoCropMode(false)
            }
            if isPaintingMask {
                setMaskBrushMode(false)
            }
            if isSamplingPointColor {
                setSamplingPointColor(false)
            }
            if isSamplingWhiteBalance {
                cancelWhiteBalanceEyedropper(restoreSnapshot: true)
            }
            if isVisualizingPointColorRange {
                toggleVisualizePointColorRange()
            }
            if isSamplingVideoPointColor {
                setSamplingVideoPointColor(false)
            }
            if isVisualizingVideoPointColorRange {
                toggleVisualizeVideoPointColorRange()
            }
            resetVideoMaskInteractionState(clearTextures: false)
            if isEditingPhotoMasks {
                setPhotoMaskEditing(false)
            }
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
            workspaceTimeline.clips.removeAll { removedIDs.contains($0.mediaItemID) }
            if let sel = selectedWorkspaceClipID, !workspaceTimeline.clips.contains(where: { $0.id == sel }) {
                selectedWorkspaceClipID = workspaceTimeline.clips.first?.id
            }
            workspacePlayheadSeconds = min(workspacePlayheadSeconds, workspaceTimeline.totalDurationSeconds)
            persistActiveProject()
            updatePollingState()
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !deleteOriginalFiles {
            showToast("已从相册移除 \(removedIDs.count) 项（保留原档）")
        } else if failedCount == 0 {
            showToast("已删除 \(deletedCount) 个原始文件并移出相册")
        } else {
            showToast("成功删除 \(deletedCount) 项，\(failedCount) 项无法删除")
        }
    }

    // MARK: - Phase 3 Screening & Video Highlight ±15s Lossless Slimming

    public func videoHighlights(for clipID: UUID) -> [VideoHighlightSegment] {
        (videoHighlightsByClipID[clipID] ?? []).sorted { $0.startSeconds < $1.startSeconds }
    }

    @discardableResult
    public func addVideoHighlight(clipID: UUID, start: Double, end: Double, label: String? = nil) -> UUID? {
        let s = max(0, min(start, end))
        let e = max(s, max(start, end))
        guard (e - s) >= VideoHighlightPlanner.minimumHighlightDuration else {
            showToast("高光片段时长需大于 0.3 秒")
            return nil
        }
        let segment = VideoHighlightSegment(startSeconds: s, endSeconds: e, label: label)
        var list = videoHighlightsByClipID[clipID] ?? []
        list.append(segment)
        list.sort { $0.startSeconds < $1.startSeconds }
        videoHighlightsByClipID[clipID] = list
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("已标记第 \(list.count) 段高光")
        return segment.id
    }

    public func updateVideoHighlight(
        clipID: UUID,
        highlightID: UUID,
        start: Double,
        end: Double,
        maxDuration: Double
    ) {
        var list = videoHighlightsByClipID[clipID] ?? []
        guard let idx = list.firstIndex(where: { $0.id == highlightID }) else { return }
        let safeMax = max(VideoHighlightPlanner.minimumHighlightDuration, maxDuration.isFinite ? maxDuration : VideoHighlightPlanner.minimumHighlightDuration)
        let minDur = min(VideoHighlightPlanner.minimumHighlightDuration, safeMax)
        let clampedStart = min(max(0, start), max(0, safeMax - minDur))
        let clampedEnd = min(max(clampedStart + minDur, end), safeMax)
        let existing = list[idx]
        list[idx] = VideoHighlightSegment(
            id: existing.id,
            startSeconds: clampedStart,
            endSeconds: clampedEnd,
            label: existing.label
        )
        list.sort { $0.startSeconds < $1.startSeconds }
        videoHighlightsByClipID[clipID] = list
    }

    public func removeVideoHighlight(clipID: UUID, highlightID: UUID) {
        var list = videoHighlightsByClipID[clipID] ?? []
        list.removeAll { $0.id == highlightID }
        videoHighlightsByClipID[clipID] = list.isEmpty ? nil : list
    }

    public func clearVideoHighlights(clipID: UUID) {
        videoHighlightsByClipID.removeValue(forKey: clipID)
    }

    public func resolvePlayableVideoURL(for item: MediaBinItem) async -> URL? {
        if let localID = item.photoLocalIdentifier {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
            guard let phAsset = assets.firstObject else { return nil }
            return await withCheckedContinuation { continuation in
                let options = PHVideoRequestOptions()
                options.version = .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options) { avAsset, _, _ in
                    if let urlAsset = avAsset as? AVURLAsset {
                        continuation.resume(returning: urlAsset.url)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
        if FileManager.default.fileExists(atPath: item.url.path) {
            return item.url
        }
        return nil
    }

    public func loadScreeningPhotoImage(for item: MediaBinItem, maxDimension: CGFloat = 1600) async -> UIImage? {
        if let localID = item.photoLocalIdentifier {
            return await fetchPhotoPreviewImage(localIdentifier: localID, maxPixelSize: maxDimension) ?? thumbnails[item.id]
        }
        let url = item.url
        let maxPx = Int(maxDimension)
        let box = await Task.detached(priority: .userInitiated) { () -> SendableUIImageBox in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return SendableUIImageBox(image: nil)
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                return SendableUIImageBox(image: nil)
            }
            return SendableUIImageBox(image: UIImage(cgImage: cg))
        }.value
        return box.image ?? thumbnails[item.id]
    }

    /// Losslessly extracts marked highlights with `±handleSeconds` (default 15s) safety buffers,
    /// verifies every output file, replaces the original item in the project with highlight-trimmed entries,
    /// and only then deletes the bloated original source video.
    public func extractHighlightsAndSlimOriginalVideo(
        clipID: UUID,
        handleSeconds: Double = VideoHighlightPlanner.defaultHandleSeconds
    ) async {
        guard !isSlimmingVideoHighlights,
              let projectID = activeProject?.id,
              let originalItem = mediaItems.first(where: { $0.id == clipID && $0.assetType == .video }) else { return }
        let highlights = videoHighlights(for: clipID)
        guard !highlights.isEmpty else {
            showToast("请先标记至少一段高光片段")
            return
        }

        isSlimmingVideoHighlights = true
        videoSlimmingProgressText = "正在准备无损高光拆切…"
        defer {
            isSlimmingVideoHighlights = false
            videoSlimmingProgressText = nil
        }

        guard let playableURL = await resolvePlayableVideoURL(for: originalItem) else {
            showToast("无法读取原视频文件，已取消瘦身")
            return
        }

        let scoped = playableURL.startAccessingSecurityScopedResource()
        defer { if scoped { playableURL.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: playableURL)
        let duration = (try? await asset.load(.duration).seconds) ?? originalItem.metadata?.durationSeconds ?? 0
        let mergedRanges = VideoHighlightPlanner.planSlimmedSegments(
            highlights: highlights,
            assetDuration: duration,
            handleSeconds: handleSeconds
        )
        guard !mergedRanges.isEmpty else {
            showToast("高光区间无效，已取消瘦身")
            return
        }

        do {
            let extractedFiles = try await VideoHighlightSlimmer.extractSlimmedFiles(
                sourceURL: playableURL,
                projectID: projectID,
                baseFilename: originalItem.filename,
                mergedRanges: mergedRanges
            ) { current, total in
                Task { @MainActor [weak self] in
                    self?.videoSlimmingProgressText = "正在无损保留高光 (\(current)/\(total))…"
                }
            }

            // Insert one project entry per marked highlight, pre-trimmed to exact In/Out while ±15s handles stay in the file.
            var addedIDs: [UUID] = []
            let baseGrade = gradesByClipID[clipID] ?? .default
            let insertIndex = mediaItems.firstIndex(where: { $0.id == clipID }) ?? mediaItems.count
            var nextInsert = insertIndex
            var highlightOrdinal = 1
            let stem = (originalItem.filename as NSString).deletingPathExtension

            for fileResult in extractedFiles {
                for mapping in fileResult.mergedRange.mappings {
                    let newID = UUID()
                    let displayName = "\(stem)_高光\(highlightOrdinal).\(fileResult.outputURL.pathExtension)"
                    highlightOrdinal += 1
                    let newItem = MediaBinItem(
                        id: newID,
                        url: fileResult.outputURL,
                        filename: displayName,
                        containerKind: .standardVideo,
                        assetType: .video,
                        captureDate: originalItem.captureDate,
                        importedDate: Date(),
                        rating: max(originalItem.rating, 3),
                        metadata: nil,
                        fileSizeBytes: fileResult.fileSizeBytes,
                        isTemporaryCopy: false,
                        scopeRootID: nil,
                        availability: .available,
                        relativePath: nil,
                        bookmarkData: nil,
                        folderBookmarkKey: nil,
                        photoLocalIdentifier: nil,
                        photoFormatBadge: nil
                    )
                    mediaItems.insert(newItem, at: min(nextInsert, mediaItems.count))
                    nextInsert += 1
                    var clippedGrade = baseGrade
                    clippedGrade.trimRange = mapping.localTrimRange
                    gradesByClipID[newID] = clippedGrade
                    addedIDs.append(newID)
                }
            }

            videoHighlightsByClipID.removeValue(forKey: clipID)
            persistActiveProject()
            enqueueMetadataAndThumbnails(for: addedIDs)

            // All slimmed files are written, verified, and indexed — now safely remove original bloated source.
            await removeItemsFromProject(ids: [clipID], deleteOriginalFiles: true)
            let savingsPct = Int((VideoHighlightPlanner.estimatedSpaceSavingsRatio(mergedRanges: mergedRanges, assetDuration: duration) * 100).rounded())
            showToast("已无损保留 \(addedIDs.count) 段高光（前后各留 \(Int(handleSeconds))s 缓冲，约省 \(savingsPct)% 空间）")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    /// Step 1 of two-step "Save as New Clip" quick-trim workflow for project videos.
    /// Losslessly saves marked highlights (+±handleSeconds safety buffers) as new verified clips
    /// and optionally saves them to iOS Photos Library when the source originated from Photos.
    /// Does NOT delete the original video; the caller presents a confirmation with space savings
    /// and calls `removeItemsFromProject(ids: [clipID], deleteOriginalFiles: true)` only if the user agrees.
    public func saveProjectVideoHighlightsAsNewClips(
        clipID: UUID,
        highlights: [VideoHighlightSegment],
        handleSeconds: Double = VideoHighlightPlanner.defaultHandleSeconds,
        alsoSaveToPhotosLibrary: Bool = true,
        onProgress: (@MainActor (String) -> Void)? = nil
    ) async throws -> SavedHighlightClipsSummary {
        guard let projectID = activeProject?.id,
              let originalItem = mediaItems.first(where: { $0.id == clipID && $0.assetType == .video }) else {
            throw VideoHighlightSlimmerError.exportFailed("未找到对应的项目视频")
        }
        guard !highlights.isEmpty else {
            throw VideoHighlightSlimmerError.noHighlightsPlanned
        }
        guard !isSlimmingVideoHighlights else {
            throw VideoHighlightSlimmerError.exportFailed("已有高光拆切任务正在进行")
        }

        isSlimmingVideoHighlights = true
        videoSlimmingProgressText = "正在准备无损存为新片段…"
        defer {
            isSlimmingVideoHighlights = false
            videoSlimmingProgressText = nil
        }

        guard let playableURL = await resolvePlayableVideoURL(for: originalItem) else {
            throw VideoHighlightSlimmerError.exportFailed("无法读取原视频文件")
        }

        let scoped = playableURL.startAccessingSecurityScopedResource()
        defer { if scoped { playableURL.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: playableURL)
        let duration = (try? await asset.load(.duration).seconds) ?? originalItem.metadata?.durationSeconds ?? 0
        let mergedRanges = VideoHighlightPlanner.planSlimmedSegments(
            highlights: highlights,
            assetDuration: duration,
            handleSeconds: handleSeconds
        )
        guard !mergedRanges.isEmpty else {
            throw VideoHighlightSlimmerError.noHighlightsPlanned
        }

        let originalBytes: Int64 = {
            if let known = originalItem.fileSizeBytes, known > 0 { return known }
            let attrs = try? FileManager.default.attributesOfItem(atPath: playableURL.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }()

        let extractedFiles = try await VideoHighlightSlimmer.extractSlimmedFiles(
            sourceURL: playableURL,
            projectID: projectID,
            baseFilename: originalItem.filename,
            mergedRanges: mergedRanges
        ) { current, total in
            Task { @MainActor [weak self] in
                let text = "正在无损存为新片段 (\(current)/\(total))…"
                self?.videoSlimmingProgressText = text
                onProgress?(text)
            }
        }

        var savedToPhotosCount = 0
        if alsoSaveToPhotosLibrary, let localID = originalItem.photoLocalIdentifier {
            let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).firstObject
            for (idx, fileResult) in extractedFiles.enumerated() {
                onProgress?("正在写入系统相册 (\(idx + 1)/\(extractedFiles.count))…")
                try await VideoHighlightSlimmer.saveVideoToPhotosLibrary(
                    fileURL: fileResult.outputURL,
                    creationDate: phAsset?.creationDate ?? originalItem.captureDate,
                    location: phAsset?.location
                )
                savedToPhotosCount += 1
            }
        }

        var addedIDs: [UUID] = []
        let baseGrade = gradesByClipID[clipID] ?? .default
        let insertIndex = mediaItems.firstIndex(where: { $0.id == clipID }) ?? mediaItems.count
        var nextInsert = insertIndex
        var highlightOrdinal = 1
        let stem = (originalItem.filename as NSString).deletingPathExtension

        for fileResult in extractedFiles {
            for mapping in fileResult.mergedRange.mappings {
                let newID = UUID()
                let displayName = "\(stem)_高光\(highlightOrdinal).\(fileResult.outputURL.pathExtension)"
                highlightOrdinal += 1
                let newItem = MediaBinItem(
                    id: newID,
                    url: fileResult.outputURL,
                    filename: displayName,
                    containerKind: .standardVideo,
                    assetType: .video,
                    captureDate: originalItem.captureDate,
                    importedDate: Date(),
                    rating: max(originalItem.rating, 3),
                    metadata: nil,
                    fileSizeBytes: fileResult.fileSizeBytes,
                    isTemporaryCopy: false,
                    scopeRootID: nil,
                    availability: .available,
                    relativePath: nil,
                    bookmarkData: nil,
                    folderBookmarkKey: nil,
                    photoLocalIdentifier: nil,
                    photoFormatBadge: nil
                )
                mediaItems.insert(newItem, at: min(nextInsert, mediaItems.count))
                nextInsert += 1
                var clippedGrade = baseGrade
                clippedGrade.trimRange = mapping.localTrimRange
                gradesByClipID[newID] = clippedGrade
                addedIDs.append(newID)
            }
        }

        videoHighlightsByClipID.removeValue(forKey: clipID)
        persistActiveProject()
        enqueueMetadataAndThumbnails(for: addedIDs)

        let totalOutputBytes = extractedFiles.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        let retainedDuration = extractedFiles.reduce(0.0) { $0 + $1.actualDurationSeconds }

        return SavedHighlightClipsSummary(
            clipCount: extractedFiles.count,
            totalOutputBytes: totalOutputBytes,
            originalFileBytes: originalBytes,
            savedToPhotosCount: savedToPhotosCount,
            retainedDurationSeconds: retainedDuration,
            originalDurationSeconds: duration,
            handleSeconds: handleSeconds
        )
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

    // MARK: - Batch Download Originals to Apple Photos

    public func cancelBatchDownloadToPhotos() {
        batchDownloadTask?.cancel()
    }

    public func batchDownloadPhotosToLibrary(
        ids: Set<UUID>,
        deleteOriginalsAfterDownload: Bool,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        guard !isBatchDownloadingToPhotos, !isBatchExporting else {
            showToast("当前有批量导出或下载任务正在进行，请稍候")
            return
        }

        let targetPhotos = mediaItems.filter {
            ids.contains($0.id) && $0.assetType == .photo && $0.availability == .available
        }
        guard !targetPhotos.isEmpty else {
            showToast("所选素材中没有可下载的在线照片")
            onComplete?()
            return
        }

        let alreadyInPhotos = targetPhotos.filter { $0.photoLocalIdentifier != nil }
        let externalPhotos = targetPhotos.filter { $0.photoLocalIdentifier == nil }

        guard !externalPhotos.isEmpty else {
            showToast("所选 \(alreadyInPhotos.count) 张照片已在系统「照片」中，无需重复下载")
            onComplete?()
            return
        }

        isBatchDownloadingToPhotos = true
        batchDownloadCurrentIndex = 0
        batchDownloadTotalCount = externalPhotos.count
        batchDownloadCurrentFilename = externalPhotos.first?.filename ?? ""

        batchDownloadTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                self.isBatchDownloadingToPhotos = false
                self.batchDownloadCurrentIndex = 0
                self.batchDownloadTotalCount = 0
                self.batchDownloadCurrentFilename = ""
                self.batchDownloadTask = nil
                self.showToast("未获得相册写入权限，请在系统设置中开启“微影”的照片权限")
                onComplete?()
                return
            }

            var succeededIDs: Set<UUID> = []
            var failedCount = 0
            var wasCancelled = false

            for (offset, item) in externalPhotos.enumerated() {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                self.batchDownloadCurrentIndex = offset + 1
                self.batchDownloadCurrentFilename = item.filename

                let saved = await self.saveDiskPhotoToPhotosLibrary(for: item)
                if saved {
                    succeededIDs.insert(item.id)
                } else {
                    failedCount += 1
                }
            }

            if deleteOriginalsAfterDownload && !succeededIDs.isEmpty {
                await self.removeItemsFromProject(ids: succeededIDs, deleteOriginalFiles: true)
            }

            self.isBatchDownloadingToPhotos = false
            self.batchDownloadCurrentIndex = 0
            self.batchDownloadTotalCount = 0
            self.batchDownloadCurrentFilename = ""
            self.batchDownloadTask = nil

            var parts: [String] = []
            if !succeededIDs.isEmpty {
                if deleteOriginalsAfterDownload {
                    parts.append("已保存 \(succeededIDs.count) 张到系统「照片」并删除原文件")
                } else {
                    parts.append("已保存 \(succeededIDs.count) 张到系统「照片」（保留原文件）")
                }
            }
            if !alreadyInPhotos.isEmpty {
                parts.append("跳过 \(alreadyInPhotos.count) 张已在「照片」中")
            }
            if failedCount > 0 {
                parts.append("\(failedCount) 张保存失败（已保留原文件）")
            }

            let summary: String
            if parts.isEmpty {
                summary = wasCancelled ? "已取消下载到「照片」" : "未能保存所选照片到系统「照片」"
            } else {
                summary = (wasCancelled ? "已取消：" : "") + parts.joined(separator: "，")
            }
            self.showToast(summary)
            onComplete?()
        }
    }

    private func saveDiskPhotoToPhotosLibrary(for item: MediaBinItem) async -> Bool {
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

        let fileURL = candidateURL
        let originalFilename = item.filename
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = originalFilename
                options.shouldMoveFile = false
                request.addResource(with: .photo, fileURL: fileURL, options: options)
            }
            return true
        } catch {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                }
                return true
            } catch {
                return false
            }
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
        trimFilmstripTask?.cancel()
        trimFilmstripTask = nil
        videoTrimFilmstrip.removeAll()
        videoTrimFilmstripClipID = nil
        activeClipAvailability = .available
        activeOfflineReason = nil
        grade = .default
        photoNoiseAnalysis = nil
        isAnalyzingPhotoNoise = false
        videoNoiseAnalysis = nil
        isAnalyzingVideoNoise = false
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
        clearWhiteBalanceEyedropperState()
        selectedPointColorID = nil
        selectedMaskPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        selectedVideoPointColorID = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        resetVideoMaskInteractionState(clearTextures: true)
        activePhotoHistogram = []
        activePhotoRGBHistogram = .empty
        showShadowClippingWarning = false
        showHighlightClippingWarning = false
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

    public func importDJIDownloadedMedia(
        fileURLs: [URL],
        highlightsByFilename: [String: [Double]],
        sessionHighlightsFallback: [Double] = [],
        failedCount: Int = 0
    ) async {
        guard !fileURLs.isEmpty else {
            if failedCount > 0 {
                showToast("DJI 素材下载失败（\(failedCount) 个）")
            }
            return
        }
        if activeProject == nil {
            let f = DateFormatter()
            f.dateFormat = "MMdd-HHmm"
            createAndOpenProject(name: "DJI Action 5 Pro \(f.string(from: Date()))", workflowMode: .video)
        }
        importFromFilePicker(urls: fileURLs)
        // Wait briefly for file scan to append items, then bridge DJI Highlight timestamps into Screening highlights.
        try? await Task.sleep(for: .milliseconds(450))
        let targetNames = Set(fileURLs.map(\.lastPathComponent))
        var bridgedCount = 0
        for item in mediaItems where item.assetType == .video && targetNames.contains(item.filename) {
            let timestamps = highlightsByFilename[item.filename] ?? sessionHighlightsFallback
            guard !timestamps.isEmpty else { continue }
            let duration = max(item.metadata?.durationSeconds ?? 0, (timestamps.max() ?? 0) + 15.0)
            let segments = DJIHighlightBridge.makeHighlightSegments(
                fromTimestamps: timestamps,
                clipDuration: duration
            )
            if !segments.isEmpty {
                videoHighlightsByClipID[item.id] = segments
                bridgedCount += segments.count
            }
        }
        if bridgedCount > 0 {
            persistActiveProject()
            let suffix = failedCount > 0 ? "（\(failedCount) 个下载失败）" : ""
            showToast("已导入 \(fileURLs.count) 个 DJI 素材并自动同步 \(bridgedCount) 处 Highlight 高光标记\(suffix)")
        } else {
            let suffix = failedCount > 0 ? "，\(failedCount) 个下载失败" : ""
            showToast("已导入 \(fileURLs.count) 个 DJI Action 5 Pro 素材\(suffix)")
        }
    }

    private struct PreparedPhotoLibraryEntry: Sendable {
        let localIdentifier: String
        let isPhoto: Bool
        let filename: String
        let fileSizeBytes: Int64?
        let creationDate: Date
        let formatBadge: String?
    }

    private struct PreparedFileImportEntry: Sendable {
        let resourceID: UUID
        let folderKey: String?
        let url: URL
        let standardizedPath: String
        let containerKind: MediaContainerKind
        let assetType: MediaAssetType
        let captureDate: Date
        let fileSizeBytes: Int64?
        let relativePath: String?
        let fileBookmarkData: Data?
        let formatBadge: String?
    }

    private struct FileImportSourceSpec: Sendable {
        let resourceID: UUID
        let url: URL
        let folderKey: String?
        let resourceBookmarkData: Data?
    }

    /// Off-main-thread batched PhotoKit metadata builder so importing 500+ photos never stalls UI.
    nonisolated private static func buildPhotoLibraryEntries(
        localIdentifiers: [String],
        existingLocalIDs: Set<String>,
        defaultPhotoExt: String,
        defaultVideoExt: String,
        fallbackPrefix: String
    ) -> [PreparedPhotoLibraryEntry] {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: localIdentifiers, options: nil)
        var entries: [PreparedPhotoLibraryEntry] = []
        entries.reserveCapacity(fetchResult.count)
        let now = Date()

        fetchResult.enumerateObjects { phAsset, _, _ in
            guard phAsset.mediaType == .video || phAsset.mediaType == .image else { return }
            let localID = phAsset.localIdentifier
            let isPhoto = phAsset.mediaType == .image

            // Skip expensive PHAssetResource IPC for assets already indexed in the project.
            if existingLocalIDs.contains(localID) {
                entries.append(PreparedPhotoLibraryEntry(
                    localIdentifier: localID,
                    isPhoto: isPhoto,
                    filename: "",
                    fileSizeBytes: nil,
                    creationDate: phAsset.creationDate ?? now,
                    formatBadge: nil
                ))
                return
            }

            let resources = PHAssetResource.assetResources(for: phAsset)
            let primaryResource: PHAssetResource? = isPhoto
                ? (resources.first(where: { $0.type == .fullSizePhoto || $0.type == .photo }) ?? resources.first)
                : (resources.first(where: { $0.type == .video }) ?? resources.first)
            let defaultExt = isPhoto ? defaultPhotoExt : defaultVideoExt
            let filename = primaryResource?.originalFilename ?? "\(fallbackPrefix)_\(localID.prefix(8)).\(defaultExt)"
            let fileSize = (primaryResource?.value(forKey: "fileSize") as? NSNumber)?.int64Value
            let formatBadge = isPhoto
                ? PhotoSupportedFormats.formatBadge(forFileExtension: (filename as NSString).pathExtension)
                : nil

            entries.append(PreparedPhotoLibraryEntry(
                localIdentifier: localID,
                isPhoto: isPhoto,
                filename: filename,
                fileSizeBytes: fileSize,
                creationDate: phAsset.creationDate ?? now,
                formatBadge: formatBadge
            ))
        }
        return entries
    }

    /// Merges prepared PhotoKit entries on MainActor in O(N) with a single batched `mediaItems.append(contentsOf:)`.
    private func mergePreparedPhotoEntries(_ entries: [PreparedPhotoLibraryEntry]) -> [UUID] {
        var indexByLocalID: [String: Int] = Dictionary(minimumCapacity: mediaItems.count)
        for (idx, item) in mediaItems.enumerated() {
            if let localID = item.photoLocalIdentifier {
                indexByLocalID[localID] = idx
            }
        }

        let now = Date()
        var newItems: [MediaBinItem] = []
        newItems.reserveCapacity(entries.count)
        var addedIDs: [UUID] = []
        addedIDs.reserveCapacity(entries.count)
        var seenNewLocalIDs: Set<String> = []
        seenNewLocalIDs.reserveCapacity(entries.count)

        for entry in entries {
            if let existingIdx = indexByLocalID[entry.localIdentifier] {
                if mediaItems[existingIdx].availability != .available {
                    mediaItems[existingIdx].availability = .available
                }
                addedIDs.append(mediaItems[existingIdx].id)
                continue
            }
            guard seenNewLocalIDs.insert(entry.localIdentifier).inserted else { continue }
            let virtualURL = URL(fileURLWithPath: "/photos/\(entry.localIdentifier)/\(entry.filename)")
            let item = MediaBinItem(
                url: virtualURL,
                filename: entry.filename,
                containerKind: .standardVideo,
                assetType: entry.isPhoto ? .photo : .video,
                captureDate: entry.creationDate,
                importedDate: now,
                rating: 0,
                metadata: nil,
                fileSizeBytes: entry.fileSizeBytes,
                isTemporaryCopy: false,
                scopeRootID: nil,
                availability: .available,
                relativePath: nil,
                bookmarkData: nil,
                folderBookmarkKey: nil,
                photoLocalIdentifier: entry.localIdentifier,
                photoFormatBadge: entry.formatBadge
            )
            newItems.append(item)
            addedIDs.append(item.id)
        }

        if !newItems.isEmpty {
            mediaItems.append(contentsOf: newItems)
        }
        return addedIDs
    }

    /// Zero-copy import of selected Photos library assets (videos or photos) directly from the Mimo-style local album grid.
    public func importPhotosLibraryAssets(localIdentifiers: [String]) async {
        guard !localIdentifiers.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }
        if activeProject == nil {
            let f = DateFormatter()
            f.dateFormat = "MMdd-HHmm"
            createAndOpenProject(name: "DJI Action 5 Pro \(f.string(from: Date()))", workflowMode: .video)
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            showToast("需要系统相册权限才能零拷贝导入本地素材")
            return
        }

        let existingLocalIDs = Set(mediaItems.compactMap(\.photoLocalIdentifier))
        let entries = await Task.detached(priority: .userInitiated) {
            Self.buildPhotoLibraryEntries(
                localIdentifiers: localIdentifiers,
                existingLocalIDs: existingLocalIDs,
                defaultPhotoExt: "JPG",
                defaultVideoExt: "MP4",
                fallbackPrefix: "DJI"
            )
        }.value
        guard !entries.isEmpty else { return }

        let addedIDs = mergePreparedPhotoEntries(entries)
        guard !addedIDs.isEmpty else { return }

        persistActiveProject()
        enqueueMetadataAndThumbnails(for: addedIDs)
        activeTab = .mediaBin
        showToast("已导入 \(addedIDs.count) 个本地素材到微影相册")
    }

    public func importFromFilePicker(urls: [URL]) {
        guard activeProject != nil, !urls.isEmpty else { return }
        isScanningFolder = true
        importErrorMessage = nil

        var sourceSpecs: [FileImportSourceSpec] = []
        sourceSpecs.reserveCapacity(urls.count)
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
            sourceSpecs.append(FileImportSourceSpec(
                resourceID: resource.id,
                url: resource.url,
                folderKey: folderKey,
                resourceBookmarkData: resource.bookmarkData
            ))
        }

        let isSingleDirectFile: Bool = {
            guard urls.count == 1, let first = urls.first else { return false }
            let isDir = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return !isDir
        }()

        let immutableSourceSpecs = sourceSpecs
        let existingPathsSnapshot = Set(mediaItems.map { $0.url.standardizedFileURL.path })

        Task {
            defer { isScanningFolder = false }

            // Offload folder scanning and per-file security bookmark creation off MainActor.
            let scanOutput = await Task.detached(priority: .userInitiated) { [immutableSourceSpecs, existingPathsSnapshot] in
                var prepared: [PreparedFileImportEntry] = []
                var emptyResourceIDs: [UUID] = []
                for spec in immutableSourceSpecs {
                    let scanned = MediaBinScanner.scan(urls: [spec.url])
                    if scanned.isEmpty {
                        emptyResourceIDs.append(spec.resourceID)
                        continue
                    }
                    prepared.reserveCapacity(prepared.count + scanned.count)
                    for file in scanned {
                        let stdPath = file.url.standardizedFileURL.path
                        let bookmarkData: Data?
                        if existingPathsSnapshot.contains(stdPath) {
                            bookmarkData = nil
                        } else if spec.folderKey != nil {
                            // Folder-scoped imports already hold the parent folder bookmark; avoid redundant per-file IPC.
                            bookmarkData = spec.resourceBookmarkData
                        } else {
                            bookmarkData = SecurityScopedMediaResource.makeBookmark(for: file.url) ?? spec.resourceBookmarkData
                        }
                        let formatBadge = file.assetType == .photo
                            ? PhotoSupportedFormats.formatBadge(forFileExtension: file.url.pathExtension)
                            : nil
                        prepared.append(PreparedFileImportEntry(
                            resourceID: spec.resourceID,
                            folderKey: spec.folderKey,
                            url: file.url,
                            standardizedPath: stdPath,
                            containerKind: file.containerKind,
                            assetType: file.assetType,
                            captureDate: file.captureDate,
                            fileSizeBytes: file.fileSizeBytes,
                            relativePath: file.relativePath,
                            fileBookmarkData: bookmarkData,
                            formatBadge: formatBadge
                        ))
                    }
                }
                return (prepared: prepared, emptyResourceIDs: emptyResourceIDs)
            }.value

            for emptyID in scanOutput.emptyResourceIDs {
                if let key = scopeRootKeyByID.removeValue(forKey: emptyID) {
                    folderBookmarksByKey.removeValue(forKey: key)
                }
                retainedResources.removeValue(forKey: emptyID)?.release()
            }

            var indexByPath: [String: Int] = Dictionary(minimumCapacity: mediaItems.count)
            for (idx, item) in mediaItems.enumerated() {
                indexByPath[item.url.standardizedFileURL.path] = idx
            }

            let now = Date()
            var newItems: [MediaBinItem] = []
            newItems.reserveCapacity(scanOutput.prepared.count)
            var addedItems: [MediaBinItem] = []
            addedItems.reserveCapacity(scanOutput.prepared.count)
            var seenNewPaths: Set<String> = []
            seenNewPaths.reserveCapacity(scanOutput.prepared.count)

            for entry in scanOutput.prepared {
                if let existingIdx = indexByPath[entry.standardizedPath] {
                    mediaItems[existingIdx].availability = .available
                    mediaItems[existingIdx].scopeRootID = entry.resourceID
                    mediaItems[existingIdx].folderBookmarkKey = entry.folderKey ?? mediaItems[existingIdx].folderBookmarkKey
                    if addedItems.isEmpty && isSingleDirectFile {
                        addedItems.append(mediaItems[existingIdx])
                    }
                    continue
                }
                guard seenNewPaths.insert(entry.standardizedPath).inserted else { continue }
                let item = MediaBinItem(
                    url: entry.url,
                    filename: entry.url.lastPathComponent,
                    containerKind: entry.containerKind,
                    assetType: entry.assetType,
                    captureDate: entry.captureDate,
                    importedDate: now,
                    rating: 0,
                    metadata: nil,
                    fileSizeBytes: entry.fileSizeBytes,
                    isTemporaryCopy: false,
                    scopeRootID: entry.resourceID,
                    availability: .available,
                    relativePath: entry.relativePath,
                    bookmarkData: entry.fileBookmarkData,
                    folderBookmarkKey: entry.folderKey,
                    photoLocalIdentifier: nil,
                    photoFormatBadge: entry.formatBadge
                )
                newItems.append(item)
                addedItems.append(item)
            }

            if !newItems.isEmpty {
                mediaItems.append(contentsOf: newItems)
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

            let existingLocalIDs = Set(mediaItems.compactMap(\.photoLocalIdentifier))
            let entries = await Task.detached(priority: .userInitiated) {
                Self.buildPhotoLibraryEntries(
                    localIdentifiers: identifiers,
                    existingLocalIDs: existingLocalIDs,
                    defaultPhotoExt: "HEIC",
                    defaultVideoExt: "MOV",
                    fallbackPrefix: "IMG"
                )
            }.value

            guard !entries.isEmpty else {
                importErrorMessage = "所选相册项目中未包含可编辑的照片或视频。"
                return
            }

            let addedIDs = mergePreparedPhotoEntries(entries)
            guard !addedIDs.isEmpty else { return }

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
                captureCurrentPhotoStyleSampleIfEligible(clipID: currentID)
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
        photoNoiseAnalysis = nil
        isAnalyzingPhotoNoise = false
        videoNoiseAnalysis = nil
        isAnalyzingVideoNoise = false
        clearWhiteBalanceEyedropperState()
        selectedPointColorID = nil
        selectedMaskPointColorID = nil
        isSamplingVideoPointColor = false
        isVisualizingVideoPointColorRange = false
        videoSamplingPreviewImage = nil
        selectedVideoPointColorID = nil
        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        resetVideoMaskInteractionState(clearTextures: true)
        activePhotoHistogram = []
        activePhotoRGBHistogram = .empty
        pendingPhotoRenderRequest = nil
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        photoHistogramTask?.cancel()
        photoHistogramTask = nil
        smartEnhanceTask?.cancel()
        smartEnhanceTask = nil
        smartEnhanceThumbnailTask?.cancel()
        smartEnhanceThumbnailTask = nil
        neighborPreloadTask?.cancel()
        neighborPreloadTask = nil
        presetThumbTask?.cancel()
        presetThumbTask = nil
        activePhotoSourceData = nil
        photoEngine.clearTransientCaches()
        presetThumbnails.removeAll()
        presetThumbnailsClipID = nil
        trimFilmstripTask?.cancel()
        trimFilmstripTask = nil
        videoTrimFilmstrip.removeAll()
        videoTrimFilmstripClipID = nil
        cachedAutoEnhanceRecipe = nil
        activePresetBaseRecipe = nil
        presetThumbnailSignature = nil
        isComputingAutoEnhance = false
        resetSmartEnhanceState(revertIfNeeded: true)
        resetVideoSmartGradeState(revertIfNeeded: true)
        activeVideoFilmLookID = nil
        videoFilmLookBaselineGrade = nil
        videoFilterThumbTask?.cancel()
        videoFilterThumbTask = nil
        videoFilterThumbnails.removeAll()
        videoFilterThumbnailsClipID = nil
        videoFilterThumbSignature = nil
        videoHistogramTask?.cancel()
        videoHistogramTask = nil
        activeVideoHistogram = []
        activeTab = .develop
        syncOrientationLock()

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
            if phase == .background {
                djiBluetooth.stopPassiveProximityWatch()
            }
            return
        }
        guard phase == .active else { return }
        lanSync.handleAppDidBecomeActive()
        djiBluetooth.startPassiveProximityWatch()
        Task {
            await djiWiFi.handleAppBecameActive()
        }
        guard activeProject != nil else { return }
        Task {
            await checkMediaAvailability(attemptAutoReconnect: true)
        }
    }

    public func checkMediaAvailability(attemptAutoReconnect: Bool = true) async {
        guard activeProject != nil else { return }
        var didReconnectActiveClip = false
        var didUpdateBindings = false

        // Batch-verify all PhotoKit localIdentifiers in a single IPC off MainActor instead of N per-item fetches.
        let photoLocalIDs = mediaItems.compactMap(\.photoLocalIdentifier)
        let existingPhotoIDs: Set<String>
        if !photoLocalIDs.isEmpty {
            existingPhotoIDs = await Task.detached(priority: .userInitiated) {
                let result = PHAsset.fetchAssets(withLocalIdentifiers: photoLocalIDs, options: nil)
                var found: Set<String> = []
                found.reserveCapacity(result.count)
                result.enumerateObjects { asset, _, _ in
                    found.insert(asset.localIdentifier)
                }
                return found
            }.value
        } else {
            existingPhotoIDs = []
        }

        for idx in mediaItems.indices {
            var item = mediaItems[idx]
            if let localID = item.photoLocalIdentifier {
                let exists = existingPhotoIDs.contains(localID)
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

    public func postToast(_ message: String) {
        showToast(message)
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

    private struct MediaProbeJob: Sendable {
        let id: UUID
        let url: URL
        let filename: String
        let fileSizeBytes: Int64?
        let assetType: MediaAssetType
        let photoLocalIdentifier: String?
        let needsThumbnail: Bool
        let needsSpec: Bool
        let needsVideoMetadata: Bool
    }

    private struct MediaProbeOutcome: Sendable {
        let id: UUID
        let thumbnail: SendableUIImageBox?
        let specBadge: String?
        let videoMetadata: VideoClipMetadata?
    }

    private struct SendablePHAssetBox: @unchecked Sendable {
        let asset: PHAsset
    }

    private struct SendablePHCachingManagerBox: @unchecked Sendable {
        let manager: PHCachingImageManager
    }

    private func enqueueMetadataAndThumbnails(for itemIDs: [UUID], preemptExisting: Bool = false) {
        guard let projectID = activeProject?.id, !itemIDs.isEmpty else { return }
        let previous = probeTask
        if preemptExisting {
            previous?.cancel()
        }

        // In Portrait Quick-Pick mode, prioritize picked portrait thumbnails first and auto-scan any newly imported photos.
        let orderedItemIDs: [UUID]
        if isPortraitQuickPickActive {
            let portraitSet = portraitQuickPickDetectedIDs
            let prioritized = itemIDs.filter { portraitSet.contains($0) }
            let rest = itemIDs.filter { !portraitSet.contains($0) }
            orderedItemIDs = prioritized + rest

            let itemByID = Dictionary(uniqueKeysWithValues: mediaItems.map { ($0.id, $0) })
            let hasUnscannedPhotos = itemIDs.contains { id in
                guard let item = itemByID[id] else { return false }
                return item.assetType == .photo && item.availability == .available && portraitQuickPickCache[id] == nil
            }
            if hasUnscannedPhotos {
                runPortraitQuickPickScan(forceRescan: false)
            }
        } else {
            orderedItemIDs = itemIDs
        }

        probeTask = Task {
            if !preemptExisting {
                await previous?.value
            }
            guard !Task.isCancelled, activeProject?.id == projectID else { return }

            // Snapshot work queue in O(N) on MainActor.
            let itemByID: [UUID: MediaBinItem] = Dictionary(uniqueKeysWithValues: mediaItems.map { ($0.id, $0) })
            var jobs: [MediaProbeJob] = []
            jobs.reserveCapacity(orderedItemIDs.count)
            for id in orderedItemIDs {
                guard let item = itemByID[id], item.availability == .available else { continue }
                let needsThumb = thumbnails[id] == nil
                let needsSpec = item.assetType == .photo && item.photoLocalIdentifier == nil && photoSpecByClipID[id] == nil
                let needsVideoMeta = item.assetType == .video && item.metadata == nil
                guard needsThumb || needsSpec || needsVideoMeta else { continue }
                jobs.append(MediaProbeJob(
                    id: id,
                    url: item.url,
                    filename: item.filename,
                    fileSizeBytes: item.fileSizeBytes,
                    assetType: item.assetType,
                    photoLocalIdentifier: item.photoLocalIdentifier,
                    needsThumbnail: needsThumb,
                    needsSpec: needsSpec,
                    needsVideoMetadata: needsVideoMeta
                ))
            }
            guard !jobs.isEmpty else { return }

            // Pre-fetch all PhotoKit PHAssets once and warm PHCachingImageManager for fast parallel thumbnails.
            let photoIDs = jobs.compactMap(\.photoLocalIdentifier)
            let cachingManagerBox = SendablePHCachingManagerBox(manager: PHCachingImageManager())
            let thumbTargetSize = CGSize(width: 320, height: 180)
            let phAssetsByLocalID: [String: SendablePHAssetBox]
            if !photoIDs.isEmpty {
                phAssetsByLocalID = await Task.detached(priority: .utility) {
                    let result = PHAsset.fetchAssets(withLocalIdentifiers: photoIDs, options: nil)
                    var map: [String: SendablePHAssetBox] = [:]
                    map.reserveCapacity(result.count)
                    var allAssets: [PHAsset] = []
                    allAssets.reserveCapacity(result.count)
                    result.enumerateObjects { asset, _, _ in
                        map[asset.localIdentifier] = SendablePHAssetBox(asset: asset)
                        allAssets.append(asset)
                    }
                    let cacheOpts = PHImageRequestOptions()
                    cacheOpts.deliveryMode = .highQualityFormat
                    cacheOpts.resizeMode = .fast
                    cacheOpts.isNetworkAccessAllowed = true
                    cachingManagerBox.manager.startCachingImages(for: allAssets, targetSize: thumbTargetSize, contentMode: .aspectFill, options: cacheOpts)
                    return map
                }.value
            } else {
                phAssetsByLocalID = [:]
            }
            defer {
                if !phAssetsByLocalID.isEmpty {
                    cachingManagerBox.manager.stopCachingImagesForAllAssets()
                }
            }

            let engine = photoEngine
            let maxConcurrency = 4
            let flushBatchSize = 12
            var pendingThumbnails: [UUID: UIImage] = [:]
            var pendingSpecs: [UUID: String] = [:]
            var pendingMetadata: [UUID: VideoClipMetadata] = [:]
            var didMutateAnyMetadata = false

            @MainActor func flushPendingToMainActor() {
                if !pendingThumbnails.isEmpty {
                    for (id, img) in pendingThumbnails {
                        thumbnails[id] = img
                    }
                    pendingThumbnails.removeAll(keepingCapacity: true)
                }
                if !pendingSpecs.isEmpty {
                    for (id, spec) in pendingSpecs {
                        photoSpecByClipID[id] = spec
                    }
                    pendingSpecs.removeAll(keepingCapacity: true)
                    didMutateAnyMetadata = true
                }
                if !pendingMetadata.isEmpty {
                    var idxByID: [UUID: Int] = Dictionary(minimumCapacity: mediaItems.count)
                    for (idx, item) in mediaItems.enumerated() {
                        idxByID[item.id] = idx
                    }
                    for (id, meta) in pendingMetadata {
                        if let idx = idxByID[id] {
                            mediaItems[idx].metadata = meta
                        }
                    }
                    pendingMetadata.removeAll(keepingCapacity: true)
                    didMutateAnyMetadata = true
                }
            }

            var nextJobIndex = 0
            await withTaskGroup(of: MediaProbeOutcome?.self) { group in
                @MainActor func enqueueOne() async {
                    guard nextJobIndex < jobs.count else { return }
                    // Yield while user is actively developing, running Smart Enhance, batch exporting, or batch downloading.
                    while activeTab == .develop || isSmartEnhanceSheetPresented || activeDevelopLoadTask != nil || isBatchExporting || isBatchDownloadingToPhotos {
                        flushPendingToMainActor()
                        if Task.isCancelled || activeProject?.id != projectID { return }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    guard !Task.isCancelled, activeProject?.id == projectID else { return }
                    let job = jobs[nextJobIndex]
                    nextJobIndex += 1
                    let preloadedPHAssetBox = job.photoLocalIdentifier.flatMap { phAssetsByLocalID[$0] }

                    group.addTask(priority: .utility) { [job, preloadedPHAssetBox, cachingManagerBox, thumbTargetSize, engine, projectID] in
                        guard !Task.isCancelled else { return nil }
                        var thumbBox: SendableUIImageBox?
                        var specBadge: String?
                        var videoMeta: VideoClipMetadata?

                        if let phAssetBox = preloadedPHAssetBox {
                            if job.needsThumbnail {
                                let img = await Self.requestCachedPhotoThumbnail(
                                    for: phAssetBox.asset,
                                    manager: cachingManagerBox.manager,
                                    targetSize: thumbTargetSize
                                )
                                if let img {
                                    ProjectStore.saveThumbnail(img, projectID: projectID, entryID: job.id)
                                    thumbBox = SendableUIImageBox(image: img)
                                }
                            }
                            if job.needsVideoMetadata,
                               let avAsset = await Self.requestPhotoAVAsset(for: phAssetBox.asset),
                               let probed = try? await AVFoundationFrameDecoder.probeMetadataAndOrientation(
                                   asset: avAsset,
                                   filename: job.filename,
                                   fileSizeBytes: job.fileSizeBytes
                               ) {
                                videoMeta = probed.metadata
                            }
                            return MediaProbeOutcome(id: job.id, thumbnail: thumbBox, specBadge: nil, videoMetadata: videoMeta)
                        }

                        if job.assetType == .photo {
                            if job.needsSpec {
                                specBadge = engine.probeSpecBadge(from: job.url)
                            }
                            if job.needsThumbnail, let cgImg = engine.generateThumbnail(from: job.url) {
                                let img = UIImage(cgImage: cgImg)
                                ProjectStore.saveThumbnail(img, projectID: projectID, entryID: job.id)
                                thumbBox = SendableUIImageBox(image: img)
                            }
                            return MediaProbeOutcome(id: job.id, thumbnail: thumbBox, specBadge: specBadge, videoMetadata: nil)
                        }

                        if job.needsVideoMetadata {
                            videoMeta = await MediaBinScanner.probeMetadata(for: job.url)
                        }
                        if job.needsThumbnail, let cgImg = await MediaBinScanner.generateThumbnail(for: job.url) {
                            let img = UIImage(cgImage: cgImg)
                            ProjectStore.saveThumbnail(img, projectID: projectID, entryID: job.id)
                            thumbBox = SendableUIImageBox(image: img)
                        }
                        return MediaProbeOutcome(id: job.id, thumbnail: thumbBox, specBadge: nil, videoMetadata: videoMeta)
                    }
                }

                for _ in 0..<min(maxConcurrency, jobs.count) {
                    await enqueueOne()
                }

                for await outcome in group {
                    if Task.isCancelled || activeProject?.id != projectID {
                        group.cancelAll()
                        break
                    }
                    if let outcome {
                        if let img = outcome.thumbnail?.image {
                            pendingThumbnails[outcome.id] = img
                        }
                        if let spec = outcome.specBadge {
                            pendingSpecs[outcome.id] = spec
                        }
                        if let meta = outcome.videoMetadata {
                            pendingMetadata[outcome.id] = meta
                        }
                        let bufferedCount = pendingThumbnails.count + pendingSpecs.count + pendingMetadata.count
                        if bufferedCount >= flushBatchSize {
                            flushPendingToMainActor()
                        }
                    }
                    await enqueueOne()
                }
            }

            flushPendingToMainActor()
            if didMutateAnyMetadata || !jobs.isEmpty {
                persistActiveProject()
            }
        }
    }

    nonisolated private static func requestCachedPhotoThumbnail(
        for phAsset: PHAsset,
        manager: PHCachingImageManager,
        targetSize: CGSize
    ) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast

        let box = await withCheckedContinuation { (continuation: CheckedContinuation<SendableUIImageBox, Never>) in
            manager.requestImage(
                for: phAsset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, _ in
                continuation.resume(returning: SendableUIImageBox(image: image))
            }
        }
        return box.image
    }

    nonisolated private static func requestPhotoAVAsset(for phAsset: PHAsset) async -> AVAsset? {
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
            applyBeginnerAutoLogRestoreIfNeeded(showToastWhenRestored: true)
            selectedVideoPointColorID = grade.pointColor.swatches.first?.id
            isSamplingVideoPointColor = false
            isVisualizingVideoPointColorRange = false
            videoSamplingPreviewImage = nil
            isBeforeAfterHeld = false
            resetVideoMaskInteractionState(clearTextures: true)
            selectedVideoMaskID = grade.masks.first?.id

            renderer?.updateOrientation(opened.decoder.orientation)
            renderer?.updateGrade(grade)
            renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
            renderer?.updateVideoMaskOverlay(enabled: false, selectedMaskID: selectedVideoMaskID)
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
                applyBeginnerAutoLogRestoreIfNeeded(showToastWhenRestored: true)
                selectedVideoPointColorID = grade.pointColor.swatches.first?.id
                isSamplingVideoPointColor = false
                isVisualizingVideoPointColorRange = false
                videoSamplingPreviewImage = nil
                isBeforeAfterHeld = false
                resetVideoMaskInteractionState(clearTextures: true)
                selectedVideoMaskID = grade.masks.first?.id

                renderer?.updateOrientation(decoder.orientation)
                renderer?.updateGrade(grade)
                renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
                renderer?.updateVideoMaskOverlay(enabled: false, selectedMaskID: selectedVideoMaskID)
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

    // MARK: - Video Trim (Apple Photos-Style Non-Destructive In/Out)

    public var resolvedVideoTrimBounds: (start: Double, end: Double) {
        grade.trimRange.resolved(forDuration: durationSeconds)
    }

    public var isVideoTrimmed: Bool {
        grade.trimRange.isTrimmed(forDuration: durationSeconds)
    }

    public var effectiveTrimmedDurationSeconds: Double {
        let bounds = resolvedVideoTrimBounds
        return max(0, bounds.end - bounds.start)
    }

    public func ensureVideoTrimFilmstripLoaded() {
        guard activeAssetType == .video,
              hasPlayableVideo,
              let clipID = selectedClipID,
              durationSeconds > 0 else { return }
        if videoTrimFilmstripClipID == clipID && !videoTrimFilmstrip.isEmpty {
            return
        }

        let asset: AVAsset?
        if let photoAsset = activePhotoAsset {
            asset = photoAsset
        } else if let url = activeSourceURL {
            asset = AVURLAsset(url: url)
        } else {
            asset = nil
        }
        guard let asset else { return }

        trimFilmstripTask?.cancel()
        videoTrimFilmstripClipID = clipID
        videoTrimFilmstrip = []

        let assetBox = SendableAVAssetBox(asset: asset)
        let totalDuration = durationSeconds
        let slotCount = 10

        trimFilmstripTask = Task.detached(priority: .utility) { [weak self] in
            guard let sourceAsset = assetBox.asset else { return }
            let generator = AVAssetImageGenerator(asset: sourceAsset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 160, height: 120)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

            var images: [UIImage] = []
            images.reserveCapacity(slotCount)

            for i in 0..<slotCount {
                if Task.isCancelled { return }
                let sampleSec = totalDuration * (Double(i) + 0.5) / Double(slotCount)
                let cmTime = CMTime(seconds: min(max(0, sampleSec), max(0, totalDuration - 0.02)), preferredTimescale: 600)
                if let result = try? await generator.image(at: cmTime) {
                    images.append(UIImage(cgImage: result.image))
                }
                if i == 2 || i == slotCount - 1 {
                    let snapshot = images
                    await MainActor.run { [weak self] in
                        guard let self,
                              !Task.isCancelled,
                              self.selectedClipID == clipID,
                              self.videoTrimFilmstripClipID == clipID else { return }
                        self.videoTrimFilmstrip = snapshot
                    }
                }
            }
        }
    }

    public func updateVideoTrimRange(start: Double, end: Double, previewTime: Double?) {
        guard durationSeconds > 0 else { return }
        if isPlaying {
            pause()
        }
        let minDur = min(0.2, durationSeconds)
        let clampedStart = min(max(0, start), max(0, durationSeconds - minDur))
        let clampedEnd = min(max(clampedStart + minDur, end), durationSeconds)

        let normalizedStart = clampedStart < 0.02 ? 0.0 : clampedStart
        let normalizedEnd: Double? = (durationSeconds - clampedEnd) < 0.02 ? nil : clampedEnd

        grade.trimRange = VideoTrimRange(startSeconds: normalizedStart, endSeconds: normalizedEnd)
        if let selectedClipID {
            gradesByClipID[selectedClipID] = grade
        }

        if let previewTime {
            let clampedPreview = min(max(0, previewTime), durationSeconds)
            currentTimeSeconds = clampedPreview
            if let decoder = activeDecoder, decoder.canPlayFrames {
                Task {
                    await decoder.seek(to: clampedPreview, accurate: false)
                    pullFrameNow()
                }
            }
        }
    }

    public func commitVideoTrimRange(previewTime: Double?) {
        if let previewTime, durationSeconds > 0 {
            let clampedPreview = min(max(0, previewTime), durationSeconds)
            currentTimeSeconds = clampedPreview
            if let selectedClipID {
                savedResumeTimeByClipID[selectedClipID] = clampedPreview
            }
            if let decoder = activeDecoder, decoder.canPlayFrames {
                Task {
                    await decoder.seek(to: clampedPreview, accurate: true)
                    pullFrameNow()
                }
            }
        }
        schedulePersistActiveProject()
    }

    public func setVideoTrimStartToCurrentTime() {
        guard durationSeconds > 0 else { return }
        let bounds = resolvedVideoTrimBounds
        let minDur = min(0.2, durationSeconds)
        let newStart = min(max(0, currentTimeSeconds), max(0, bounds.end - minDur))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        updateVideoTrimRange(start: newStart, end: bounds.end, previewTime: newStart)
        commitVideoTrimRange(previewTime: newStart)
    }

    public func setVideoTrimEndToCurrentTime() {
        guard durationSeconds > 0 else { return }
        let bounds = resolvedVideoTrimBounds
        let minDur = min(0.2, durationSeconds)
        let newEnd = max(min(durationSeconds, currentTimeSeconds), min(durationSeconds, bounds.start + minDur))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        updateVideoTrimRange(start: bounds.start, end: newEnd, previewTime: newEnd)
        commitVideoTrimRange(previewTime: newEnd)
    }

    public func resetVideoTrimRange() {
        grade.trimRange = .full
        if let selectedClipID {
            gradesByClipID[selectedClipID] = grade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        persistActiveProject()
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
            let bounds = resolvedVideoTrimBounds
            let needsSeekToStart = isVideoTrimmed && (
                currentTimeSeconds < bounds.start - 0.03 ||
                currentTimeSeconds >= bounds.end - 0.05
            )
            if needsSeekToStart {
                let targetClipID = selectedClipID
                currentTimeSeconds = bounds.start
                Task { [weak self] in
                    await decoder.seek(to: bounds.start, accurate: true)
                    guard let self,
                          self.selectedClipID == targetClipID,
                          let active = self.activeDecoder,
                          active.canPlayFrames else { return }
                    self.pullFrameNow()
                    active.play()
                    self.isPlaying = true
                    self.startPlaybackLoop()
                    self.ensureReachabilityPolling()
                }
            } else {
                decoder.play()
                isPlaying = true
                startPlaybackLoop()
                ensureReachabilityPolling()
            }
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
            let liveTime = decoder.currentTimeSeconds
            if isVideoTrimmed {
                let bounds = resolvedVideoTrimBounds
                if liveTime >= bounds.end - 0.02 {
                    decoder.pause()
                    isPlaying = false
                    stopPlaybackLoop()
                    currentTimeSeconds = bounds.end
                    if let selectedClipID {
                        savedResumeTimeByClipID[selectedClipID] = bounds.end
                    }
                    updatePollingState()
                    return
                }
            }
            currentTimeSeconds = liveTime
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
        let initialTarget = (targetSeconds <= 0.05 && isVideoTrimmed)
            ? resolvedVideoTrimBounds.start
            : targetSeconds
        let clampedTarget = max(0, min(initialTarget, max(0, decoder.durationSeconds)))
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
        generateVideoFilterThumbnailsIfNeeded(force: true)
        refreshVideoHistogram(immediate: true)
    }

    public func updateSelectedParameterValue(_ newValue: Double) {
        grade.basic[selectedParameter] = newValue
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram()
        }
    }

    public func resetSelectedParameter() {
        grade.basic.reset(parameter: selectedParameter)
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram(immediate: true)
        }
    }

    public func resetAllParameters() {
        grade.basic.reset()
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram(immediate: true)
        }
    }

    // MARK: - Video Tone Curve, HSL Color Mixer, Point Color & Atmosphere Effects

    public func setVideoGradeSubTab(_ tab: VideoGradeSubTab) {
        selectedVideoGradeSubTab = tab
        if tab == .curve {
            refreshVideoHistogram(immediate: true)
        }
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

    public func updateVideoEffects(_ update: (inout VideoEffectsSettings) -> Void) {
        update(&grade.effects)
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func resetVideoEffects() {
        grade.effects.reset()
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func commitVideoEffects() {
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        persistActiveProject()
    }

    // MARK: - Dual Develop Experience Mode (调色师 / 萌新)

    public func setDevelopExperienceMode(_ mode: DevelopExperienceMode) {
        guard developExperienceMode != mode else { return }
        developExperienceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: DevelopExperienceMode.userDefaultsKey)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        if mode == .beginner {
            if isSamplingPointColor { setSamplingPointColor(false) }
            if isSamplingWhiteBalance { cancelWhiteBalanceEyedropper(restoreSnapshot: true) }
            if isVisualizingPointColorRange { toggleVisualizePointColorRange() }
            if isEditingPhotoMasks { setPhotoMaskEditing(false) }
            if isSamplingVideoPointColor { setSamplingVideoPointColor(false) }
            if isDrawingVideoMaskBox { setDrawingVideoMaskBox(false) }
            if isPaintingVideoMaskBrush { setPaintingVideoMaskBrush(false) }
            applyBeginnerAutoLogRestoreIfNeeded(showToastWhenRestored: false)
        }

        showToast("已切换至「\(mode.fullTitle)」")
    }

    public func toggleDevelopExperienceMode() {
        setDevelopExperienceMode(developExperienceMode.toggled)
    }

    /// In Beginner mode, automatically restores detected Log / HLG footage to Rec.709
    /// when `inputProfile == .off` so beginners never face flat grey Log footage.
    public func applyBeginnerAutoLogRestoreIfNeeded(showToastWhenRestored: Bool = true) {
        guard developExperienceMode == .beginner,
              activeAssetType == .video,
              grade.inputProfile == .off,
              let suggested = metadata?.logProfileHint.suggestedInputProfile,
              suggested != .off else {
            return
        }
        grade.inputProfile = suggested
        if let selectedClipID {
            gradesByClipID[selectedClipID] = grade
        }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
        if showToastWhenRestored {
            showToast("已自动还原 \(suggested.shortLabel) 色彩")
        }
    }

    public func updateBeginnerVideoGrade(_ mutate: (inout MobileGradeConfiguration) -> Void) {
        mutate(&grade)
        if let selectedClipID {
            gradesByClipID[selectedClipID] = grade
        }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func commitBeginnerVideoGrade() {
        if let selectedClipID {
            gradesByClipID[selectedClipID] = grade
        }
        persistActiveProject()
    }

    public func resetBeginnerVideoAdjustments() {
        grade.basic.reset()
        grade.effects.bloom = 0
        grade.effects.grain = 0
        if let selectedClipID {
            gradesByClipID[selectedClipID] = grade
        }
        renderer?.updateGrade(grade)
        persistActiveProject()
        showToast("已重置画面微调")
    }

    public var videoAIDenoiseCoreMLSlotStatus: AIDenoiseCoreMLSlotStatus {
        VideoAIDenoiseModelRegistry.shared.slotStatus
    }

    public func updateVideoDenoise(_ update: (inout VideoDenoiseSettings) -> Void) {
        update(&grade.denoise)
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func resetVideoDenoise() {
        grade.denoise = .default
        videoNoiseAnalysis = nil
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        persistActiveProject()
    }

    public func commitVideoDenoise() {
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        persistActiveProject()
    }

    public func analyzeActiveVideoNoise() {
        guard activeAssetType == .video, !isAnalyzingVideoNoise, let renderer else { return }
        isAnalyzingVideoNoise = true
        let targetClipID = selectedClipID
        Task { [weak self] in
            let analysis = await Task.detached(priority: .userInitiated) {
                renderer.analyzeCurrentFrameNoise()
            }.value
            guard let self, self.selectedClipID == targetClipID else { return }
            self.isAnalyzingVideoNoise = false
            guard let analysis else {
                self.showToast("请先播放或定位到有效视频帧")
                return
            }
            self.videoNoiseAnalysis = analysis
            self.grade.denoise = analysis.recommended
            if let selectedClipID = self.selectedClipID {
                self.gradesByClipID[selectedClipID] = self.grade
            }
            self.renderer?.updateGrade(self.grade)
            self.schedulePersistActiveProject()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.showToast("AI 帧噪点评估：\(analysis.severityLabel)")
        }
    }

    public func setVideoToneCurve(_ curve: ToneCurveSettings) {
        grade.toneCurve = curve
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        refreshVideoHistogram()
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

    // MARK: - Video Masking & Lightweight Real-Time Tracking

    public var selectedVideoMask: VideoMaskLayer? {
        if let id = selectedVideoMaskID,
           let matched = grade.masks.first(where: { $0.id == id }) {
            return matched
        }
        return grade.masks.first
    }

    public var activeVideoContentAspect: CGFloat {
        if videoMaskCanvasAspect > 0.1 {
            return videoMaskCanvasAspect
        }
        if let meta = metadata, meta.pixelWidth > 0, meta.pixelHeight > 0 {
            return CGFloat(meta.pixelWidth) / CGFloat(meta.pixelHeight)
        }
        return 16.0 / 9.0
    }

    public func resetVideoMaskInteractionState(clearTextures: Bool) {
        videoMaskTrackingTask?.cancel()
        videoMaskTrackingTask = nil
        isTrackingVideoMask = false
        videoMaskTrackingProgress = 0
        isGeneratingVideoMask = false
        isDrawingVideoMaskBox = false
        isPaintingVideoMaskBrush = false
        isVideoMaskOverlayVisible = false
        if clearTextures {
            selectedVideoMaskID = nil
            renderer?.clearAllVideoMaskTextures()
        }
        renderer?.updateVideoMaskOverlay(enabled: false, selectedMaskID: selectedVideoMaskID)
    }

    public func selectVideoMask(id: UUID) {
        guard grade.masks.contains(where: { $0.id == id }) else { return }
        selectedVideoMaskID = id
        renderer?.updateVideoMaskOverlay(enabled: isVideoMaskOverlayVisible, selectedMaskID: id)
        renderer?.updateGrade(grade)
    }

    public func toggleVideoMaskOverlay() {
        isVideoMaskOverlayVisible.toggle()
        renderer?.updateVideoMaskOverlay(enabled: isVideoMaskOverlayVisible, selectedMaskID: selectedVideoMask?.id)
    }

    public func setDrawingVideoMaskBox(_ enabled: Bool) {
        if enabled {
            if isPlaying { pause() }
            if isBeforeAfterHeld { setBeforeAfterHeld(false) }
            if isSamplingVideoPointColor { setSamplingVideoPointColor(false) }
            if let captured = renderer?.captureCurrentFrameForColorSampling() {
                videoMaskCanvasAspect = captured.aspect
            }
            isPaintingVideoMaskBrush = false
            isDrawingVideoMaskBox = true
        } else {
            isDrawingVideoMaskBox = false
        }
    }

    public func setPaintingVideoMaskBrush(_ enabled: Bool) {
        if enabled {
            if isPlaying { pause() }
            if isBeforeAfterHeld { setBeforeAfterHeld(false) }
            if isSamplingVideoPointColor { setSamplingVideoPointColor(false) }
            if let captured = renderer?.captureCurrentFrameForColorSampling() {
                videoMaskCanvasAspect = captured.aspect
            }
            isDrawingVideoMaskBox = false
            isPaintingVideoMaskBrush = true
        } else {
            isPaintingVideoMaskBrush = false
        }
    }

    public func addVideoMask(
        kind: VideoMaskKind,
        seedBox: VideoMaskNormalizedRect? = nil,
        brushPoints: [VideoMaskBrushPoint] = []
    ) {
        guard hasPlayableVideo else {
            showToast("当前视频尚未就绪")
            return
        }
        guard !isGeneratingVideoMask else { return }
        guard grade.masks.count < 6 else {
            showToast("单个视频最多支持 6 个蒙版图层")
            return
        }
        if isPlaying { pause() }
        if isBeforeAfterHeld { setBeforeAfterHeld(false) }
        guard let captured = renderer?.captureCurrentFrameForColorSampling() else {
            showToast("当前视频帧尚未就绪，请稍后再试")
            return
        }

        videoMaskCanvasAspect = captured.aspect
        let frameBox = SendableCGImageBox(image: captured.cgImage)
        let anchorTime = currentTimeSeconds
        let existingCount = grade.masks.filter { $0.kind == kind }.count
        let maskName = existingCount == 0 ? kind.displayName : "\(kind.displayName) \(existingCount + 1)"
        isGeneratingVideoMask = true

        Task {
            let result: VideoMaskGenerationResult? = await Task.detached(priority: .userInitiated) {
                guard let sourceImage = frameBox.image else { return nil }
                return VideoMaskTracker.generateAnchorMask(
                    from: sourceImage,
                    kind: kind,
                    seedBox: seedBox,
                    brushPoints: brushPoints
                )
            }.value

            await MainActor.run {
                self.isGeneratingVideoMask = false
                guard let result else {
                    self.showToast("当前视频帧尚未就绪，请稍后再试")
                    return
                }
                let maskID = UUID()
                self.renderer?.updateVideoMaskTexture(maskID: maskID, cgImage: result.maskImage)
                let initialKeyframe = VideoMaskTransformKeyframe(
                    timeSeconds: anchorTime,
                    centerX: result.bounds.centerX,
                    centerY: result.bounds.centerY,
                    width: result.bounds.width,
                    height: result.bounds.height,
                    confidence: result.confidence
                )
                let layer = VideoMaskLayer(
                    id: maskID,
                    name: maskName,
                    kind: kind,
                    isEnabled: true,
                    isInverted: false,
                    anchorTimeSeconds: anchorTime,
                    anchorBounds: result.bounds,
                    keyframes: [initialKeyframe],
                    brushPoints: brushPoints,
                    trackingMode: .lightweightKeyframes,
                    adjustments: .default,
                    hasRasterizedAnchorMask: true
                )
                self.grade.masks.append(layer)
                self.selectedVideoMaskID = maskID
                self.isVideoMaskOverlayVisible = true
                if let selectedClipID = self.selectedClipID {
                    self.gradesByClipID[selectedClipID] = self.grade
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self.renderer?.updateGrade(self.grade)
                self.renderer?.updateVideoMaskOverlay(enabled: true, selectedMaskID: maskID)
                self.schedulePersistActiveProject()
                self.showToast(result.summary)
            }
        }
    }

    public func commitVideoMaskBox(rect: VideoMaskNormalizedRect) {
        isDrawingVideoMaskBox = false
        addVideoMask(kind: .box, seedBox: rect)
    }

    public func commitVideoMaskBrushStroke(points: [VideoMaskBrushPoint]) {
        isPaintingVideoMaskBrush = false
        guard !points.isEmpty else { return }
        addVideoMask(kind: .brush, brushPoints: points)
    }

    public func toggleSelectedVideoMaskEnabled() {
        guard let id = selectedVideoMask?.id,
              let idx = grade.masks.firstIndex(where: { $0.id == id }) else { return }
        grade.masks[idx].isEnabled.toggle()
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func toggleSelectedVideoMaskInverted() {
        guard let id = selectedVideoMask?.id,
              let idx = grade.masks.firstIndex(where: { $0.id == id }) else { return }
        grade.masks[idx].isInverted.toggle()
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func updateSelectedVideoMaskAdjustments(_ mutate: (inout VideoMaskAdjustments) -> Void) {
        guard let id = selectedVideoMask?.id,
              let idx = grade.masks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&grade.masks[idx].adjustments)
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func resetSelectedVideoMaskAdjustments() {
        guard let id = selectedVideoMask?.id,
              let idx = grade.masks.firstIndex(where: { $0.id == id }) else { return }
        grade.masks[idx].adjustments = .default
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func setVideoMaskTrackingMode(_ mode: VideoMaskTrackingMode) {
        guard let id = selectedVideoMask?.id,
              let idx = grade.masks.firstIndex(where: { $0.id == id }) else { return }
        if mode == .cloudPrecisionReserved {
            if let installed = aiGovernance.installedPrecisionTrackingModel {
                grade.masks[idx].trackingMode = .cloudPrecisionReserved
                if let selectedClipID { gradesByClipID[selectedClipID] = grade }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                renderer?.updateGrade(grade)
                schedulePersistActiveProject()
                showToast("已切换至精细追踪：\(installed.descriptor.name)（\(installed.descriptor.tier.shortLabel)）")
            } else {
                showToast("请先在首页「AI 与模型中心 → 云端模型库」按需下载视频精准追踪模型")
            }
            return
        }
        grade.masks[idx].trackingMode = mode
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
    }

    public func deleteSelectedVideoMask() {
        guard let id = selectedVideoMask?.id,
              let idx = grade.masks.firstIndex(where: { $0.id == id }) else { return }
        cancelVideoMaskTracking()
        grade.masks.remove(at: idx)
        renderer?.removeVideoMaskTexture(maskID: id)
        if grade.masks.isEmpty {
            selectedVideoMaskID = nil
            isVideoMaskOverlayVisible = false
        } else {
            let nextIdx = min(idx, grade.masks.count - 1)
            selectedVideoMaskID = grade.masks[nextIdx].id
        }
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        renderer?.updateVideoMaskOverlay(enabled: isVideoMaskOverlayVisible, selectedMaskID: selectedVideoMaskID)
        schedulePersistActiveProject()
    }

    public func clearAllVideoMasks() {
        guard !grade.masks.isEmpty else { return }
        cancelVideoMaskTracking()
        grade.masks.removeAll()
        selectedVideoMaskID = nil
        isVideoMaskOverlayVisible = false
        isDrawingVideoMaskBox = false
        isPaintingVideoMaskBrush = false
        renderer?.clearAllVideoMaskTextures()
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderer?.updateGrade(grade)
        renderer?.updateVideoMaskOverlay(enabled: false, selectedMaskID: nil)
        schedulePersistActiveProject()
    }

    public func trackSelectedVideoMask() {
        guard let mask = selectedVideoMask else {
            showToast("请先创建一个视频蒙版")
            return
        }
        guard let assetURL = activeSourceURL else {
            showToast("当前视频源不可用，无法执行追踪")
            return
        }
        guard durationSeconds > 0.1 else { return }
        if isPlaying { pause() }
        cancelVideoMaskTracking()

        let trimBounds = grade.trimRange.resolved(forDuration: durationSeconds)
        let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState
        let maxKeyframes: Int
        if isLowPower || thermal == .critical {
            maxKeyframes = 12
            showToast("省电/温控模式：启用轻量稀疏追踪（最多 12 关键帧）")
        } else if thermal == .serious {
            maxKeyframes = 18
        } else {
            maxKeyframes = 28
        }

        let targetMaskID = mask.id
        let anchorTime = mask.anchorTimeSeconds
        let anchorBounds = mask.anchorBounds
        isTrackingVideoMask = true
        videoMaskTrackingProgress = 0.02

        let progressHandler: @Sendable (VideoMaskTrackingProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                self?.videoMaskTrackingProgress = progress.fraction
            }
        }

        videoMaskTrackingTask = Task { [weak self] in
            let keyframes = await VideoMaskTracker.trackLightweightKeyframes(
                assetURL: assetURL,
                anchorTimeSeconds: anchorTime,
                anchorBounds: anchorBounds,
                trimStart: trimBounds.start,
                trimEnd: trimBounds.end,
                maxKeyframes: maxKeyframes,
                onProgress: progressHandler
            )

            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.isTrackingVideoMask = false
                self.videoMaskTrackingProgress = 0
                self.videoMaskTrackingTask = nil
                guard let idx = self.grade.masks.firstIndex(where: { $0.id == targetMaskID }) else { return }
                self.grade.masks[idx].keyframes = keyframes
                self.grade.masks[idx].trackingMode = .lightweightKeyframes
                if let selectedClipID = self.selectedClipID {
                    self.gradesByClipID[selectedClipID] = self.grade
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.renderer?.updateGrade(self.grade)
                self.schedulePersistActiveProject()
                self.showToast("轻量追踪完成（\(keyframes.count) 个关键帧 · 60fps 实时插值）")
            }
        }
    }

    public func cancelVideoMaskTracking() {
        videoMaskTrackingTask?.cancel()
        videoMaskTrackingTask = nil
        isTrackingVideoMask = false
        videoMaskTrackingProgress = 0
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
        generateVideoFilterThumbnailsIfNeeded(force: true)
        refreshVideoHistogram(immediate: true)
    }

    public func updateVideoLUTIntensity(_ newValue: Double) {
        let clamped = min(max(newValue, 0.0), 1.0)
        grade.lutIntensity = clamped
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram()
        }
    }

    public func resetVideoLUT() {
        grade.inputProfile = .off
        grade.lookPresetID = nil
        grade.lutIntensity = 1.0
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        generateVideoFilterThumbnailsIfNeeded(force: true)
        refreshVideoHistogram(immediate: true)
    }

    // MARK: - Creative Video Filters, Custom Presets & Live Thumbnails

    public func applyVideoFilmLook(_ preset: VideoFilmLookPreset) {
        guard hasPlayableVideo else { return }
        if activeVideoFilmLookID == nil {
            videoFilmLookBaselineGrade = grade
        }
        let base = videoFilmLookBaselineGrade ?? grade
        var updatedBase = base
        updatedBase.inputProfile = grade.inputProfile
        updatedBase.lookPresetID = grade.lookPresetID
        updatedBase.lutIntensity = grade.lutIntensity
        updatedBase.trimRange = grade.trimRange
        updatedBase.pointColor = grade.pointColor
        videoFilmLookBaselineGrade = updatedBase

        activeVideoFilmLookID = preset.id
        let nextGrade = preset.apply(
            to: updatedBase,
            intensity: videoFilmLookIntensity,
            preserveBalance: videoFilmLookPreserveBalance
        )
        grade = nextGrade
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram(immediate: true)
        }
    }

    public func clearVideoFilmLook() {
        guard hasPlayableVideo else { return }
        let preservedInput = grade.inputProfile
        let preservedLook = grade.lookPresetID
        let preservedLUTIntensity = grade.lutIntensity
        let preservedTrim = grade.trimRange
        let preservedPointColor = grade.pointColor
        if let baseline = videoFilmLookBaselineGrade {
            grade = baseline
        } else {
            grade.basic = .default
            grade.toneCurve = .default
            grade.colorMixer = .default
            grade.effects = .default
        }
        grade.inputProfile = preservedInput
        grade.lookPresetID = preservedLook
        grade.lutIntensity = preservedLUTIntensity
        grade.trimRange = preservedTrim
        grade.pointColor = preservedPointColor
        activeVideoFilmLookID = nil
        videoFilmLookBaselineGrade = nil
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram(immediate: true)
        }
    }

    public func updateVideoFilmLookIntensity(_ newValue: Double) {
        let clamped = min(max(newValue, 0.0), 1.0)
        videoFilmLookIntensity = clamped
        guard let activeID = activeVideoFilmLookID,
              let preset = VideoFilmLookPreset.preset(id: activeID, userPresets: userVideoPresets) else { return }
        let base = videoFilmLookBaselineGrade ?? grade
        var updatedBase = base
        updatedBase.inputProfile = grade.inputProfile
        updatedBase.lookPresetID = grade.lookPresetID
        updatedBase.lutIntensity = grade.lutIntensity
        updatedBase.trimRange = grade.trimRange
        updatedBase.pointColor = grade.pointColor
        grade = preset.apply(
            to: updatedBase,
            intensity: clamped,
            preserveBalance: videoFilmLookPreserveBalance
        )
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        schedulePersistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram()
        }
    }

    public func toggleVideoFilmLookPreserveBalance() {
        videoFilmLookPreserveBalance.toggle()
        guard let activeID = activeVideoFilmLookID,
              let preset = VideoFilmLookPreset.preset(id: activeID, userPresets: userVideoPresets) else { return }
        let base = videoFilmLookBaselineGrade ?? grade
        var updatedBase = base
        updatedBase.inputProfile = grade.inputProfile
        updatedBase.lookPresetID = grade.lookPresetID
        updatedBase.lutIntensity = grade.lutIntensity
        updatedBase.trimRange = grade.trimRange
        updatedBase.pointColor = grade.pointColor
        grade = preset.apply(
            to: updatedBase,
            intensity: videoFilmLookIntensity,
            preserveBalance: videoFilmLookPreserveBalance
        )
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
    }

    public func saveCurrentVideoGradeAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let newPreset = VideoFilmLookPreset(
            id: UUID(),
            name: trimmed,
            category: .custom,
            summary: "自定义视频预设",
            swatchHexes: ["#23262B", "#8F96A3", "#E8E6E1"],
            basic: grade.basic,
            toneCurve: grade.toneCurve,
            colorMixer: grade.colorMixer,
            effects: grade.effects,
            isBuiltIn: false
        )
        userVideoPresets.insert(newPreset, at: 0)
        VideoPresetStore.saveUserPresets(userVideoPresets)
        activeVideoFilmLookID = newPreset.id
        videoFilmLookIntensity = 1.0
        generateVideoFilterThumbnailsIfNeeded(force: true)
        showToast("已保存视频预设「\(trimmed)」")
    }

    public func renameUserVideoPreset(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = userVideoPresets.firstIndex(where: { $0.id == id }) else { return }
        let old = userVideoPresets[idx]
        userVideoPresets[idx] = VideoFilmLookPreset(
            id: old.id,
            name: trimmed,
            category: .custom,
            summary: old.summary,
            swatchHexes: old.swatchHexes,
            basic: old.basic,
            toneCurve: old.toneCurve,
            colorMixer: old.colorMixer,
            effects: old.effects,
            isBuiltIn: false
        )
        VideoPresetStore.saveUserPresets(userVideoPresets)
        showToast("已重命名为「\(trimmed)」")
    }

    public func deleteUserVideoPreset(id: UUID) {
        guard let idx = userVideoPresets.firstIndex(where: { $0.id == id }) else { return }
        let removed = userVideoPresets.remove(at: idx)
        VideoPresetStore.saveUserPresets(userVideoPresets)
        if activeVideoFilmLookID == id {
            activeVideoFilmLookID = nil
        }
        videoFilterThumbnails.removeValue(forKey: id.uuidString)
        showToast("已删除预设「\(removed.name)」")
    }

    public func generateVideoFilterThumbnailsIfNeeded(force: Bool = false) {
        guard hasPlayableVideo, let clipID = selectedClipID, let renderer else { return }
        let signature = "\(clipID.uuidString)|\(grade.inputProfile.rawValue)|\(grade.lookPresetID ?? "none")|\(userVideoPresets.map { $0.id.uuidString }.joined(separator: ","))"
        if !force && videoFilterThumbSignature == signature && !videoFilterThumbnails.isEmpty {
            return
        }
        videoFilterThumbSignature = signature
        videoFilterThumbnailsClipID = clipID
        videoFilterThumbTask?.cancel()

        var baseGrade = MobileGradeConfiguration.default
        baseGrade.inputProfile = grade.inputProfile
        baseGrade.lookPresetID = grade.lookPresetID
        baseGrade.lutIntensity = grade.lutIntensity
        let allPresets = VideoFilmLookPreset.builtInPresets + userVideoPresets

        videoFilterThumbTask = Task.detached(priority: .utility) { [weak self] in
            if let noneCG = renderer.renderFilterThumbnailCGImage(for: baseGrade, maxLongEdge: 150) {
                let img = UIImage(cgImage: noneCG)
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.selectedClipID == clipID else { return }
                    self.videoFilterThumbnails["none"] = img
                }
            }
            for preset in allPresets {
                if Task.isCancelled { return }
                let previewGrade = preset.apply(to: baseGrade, intensity: 0.85, preserveBalance: false)
                if let cg = renderer.renderFilterThumbnailCGImage(for: previewGrade, maxLongEdge: 150) {
                    let img = UIImage(cgImage: cg)
                    let key = preset.id.uuidString
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled, self.selectedClipID == clipID else { return }
                        self.videoFilterThumbnails[key] = img
                    }
                }
            }
        }
    }

    public var activeVideoRGBHistogram: PhotoRGBHistogram {
        guard !activeVideoHistogram.isEmpty else { return .empty }
        let shadowClip = (activeVideoHistogram.first ?? 0) > 0.35
        let highlightClip = (activeVideoHistogram.last ?? 0) > 0.35
        return PhotoRGBHistogram(
            red: activeVideoHistogram,
            green: activeVideoHistogram,
            blue: activeVideoHistogram,
            luma: activeVideoHistogram,
            hasShadowClipping: shadowClip,
            hasHighlightClipping: highlightClip
        )
    }

    public func toggleVideoHistogram() {
        isVideoHistogramVisible.toggle()
        UserDefaults.standard.set(isVideoHistogramVisible, forKey: "veyo.video.histogramVisible")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if isVideoHistogramVisible {
            refreshVideoHistogram(immediate: true)
        }
    }

    public func refreshVideoHistogram(immediate: Bool = false) {
        guard hasPlayableVideo, let clipID = selectedClipID, let renderer else { return }
        videoHistogramTask?.cancel()
        videoHistogramTask = Task.detached(priority: .utility) { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(45))
            }
            guard !Task.isCancelled else { return }
            let bins = renderer.computeCurrentFrameLuminanceHistogram(bins: 64)
            guard !Task.isCancelled, !bins.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self, self.selectedClipID == clipID else { return }
                self.activeVideoHistogram = bins
            }
        }
    }

    // MARK: - Copy / Paste Grade (Single & Batch, Photo & Video)

    public func copyActivePhotoGrade() {
        guard activeAssetType == .photo, let item = selectedMediaItem else { return }
        copiedPhotoGrade = photoGrade
        copiedPhotoGradeSourceName = item.filename
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("已复制照片调色参数")
    }

    public func pasteCopiedPhotoGrade() {
        guard activeAssetType == .photo, let clipID = selectedClipID, let copied = copiedPhotoGrade else { return }
        var merged = copied
        merged.crop = photoGrade.crop
        merged.cropAspect = photoGrade.cropAspect
        merged.rotationQuarterTurns = photoGrade.rotationQuarterTurns
        photoGrade = merged
        photoGradesByClipID[clipID] = merged
        refreshPhotoPreview()
        persistActiveProject()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast("已粘贴照片调色（保留当前裁切）")
    }

    public func copyActiveVideoGrade() {
        guard activeAssetType == .video, let item = selectedMediaItem else { return }
        copiedVideoGrade = grade
        copiedVideoGradeSourceName = item.filename
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("已复制视频调色参数")
    }

    public func pasteCopiedVideoGrade() {
        guard activeAssetType == .video, let clipID = selectedClipID, let copied = copiedVideoGrade else { return }
        var merged = copied
        merged.trimRange = grade.trimRange
        grade = merged
        gradesByClipID[clipID] = merged
        if let lookID = merged.lookPresetID, VideoBuiltInLook.from(presetID: lookID) == nil {
            renderer?.preloadCustomLUT(id: lookID)
        }
        renderer?.updateGrade(merged)
        persistActiveProject()
        if selectedVideoGradeSubTab == .curve || isVideoHistogramVisible {
            refreshVideoHistogram(immediate: true)
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast("已粘贴视频调色（保留当前剪辑入出点）")
    }

    public func copyGradeFromMediaItem(id: UUID) {
        guard let item = mediaItems.first(where: { $0.id == id }) else { return }
        if item.assetType == .photo {
            copiedPhotoGrade = effectivePhotoGrade(for: id)
            copiedPhotoGradeSourceName = item.filename
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已复制照片「\(item.filename)」调色")
        } else {
            copiedVideoGrade = effectiveVideoGrade(for: id)
            copiedVideoGradeSourceName = item.filename
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已复制视频「\(item.filename)」调色")
        }
    }

    public func canPasteGrade(to ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty else { return false }
        for item in mediaItems where ids.contains(item.id) {
            if item.assetType == .photo && copiedPhotoGrade != nil { return true }
            if item.assetType == .video && copiedVideoGrade != nil { return true }
        }
        return false
    }

    public func pasteGradeToMediaItems(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var photoCount = 0
        var videoCount = 0

        for item in mediaItems where ids.contains(item.id) {
            if item.assetType == .photo, let copied = copiedPhotoGrade {
                let existing = effectivePhotoGrade(for: item.id)
                var merged = copied
                merged.crop = existing.crop
                merged.cropAspect = existing.cropAspect
                merged.rotationQuarterTurns = existing.rotationQuarterTurns
                photoGradesByClipID[item.id] = merged
                if item.id == selectedClipID && activeAssetType == .photo {
                    photoGrade = merged
                    refreshPhotoPreview()
                }
                photoCount += 1
            } else if item.assetType == .video, let copied = copiedVideoGrade {
                let existing = effectiveVideoGrade(for: item.id)
                var merged = copied
                merged.trimRange = existing.trimRange
                gradesByClipID[item.id] = merged
                if item.id == selectedClipID && activeAssetType == .video {
                    grade = merged
                    renderer?.updateGrade(merged)
                }
                videoCount += 1
            }
        }

        let total = photoCount + videoCount
        guard total > 0 else {
            showToast("没有匹配类型的可粘贴调色参数")
            return
        }
        persistActiveProject()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if photoCount > 0 && videoCount > 0 {
            showToast("已批量粘贴调色到 \(photoCount) 张照片与 \(videoCount) 段视频")
        } else if photoCount > 0 {
            showToast("已批量粘贴调色到 \(photoCount) 张照片")
        } else {
            showToast("已批量粘贴调色到 \(videoCount) 段视频")
        }
    }

    public func openVideoSmartGradeSheet() {
        guard hasPlayableVideo, let clipID = selectedClipID else {
            showToast("请先选择一个可播放的视频片段")
            return
        }
        let resolvedAsset: AVAsset? = activePhotoAsset ?? activeSourceURL.map { AVURLAsset(url: $0) }
        guard let asset = resolvedAsset else {
            showToast("无法读取当前视频素材")
            return
        }

        videoSmartGradeTask?.cancel()
        let baseline = grade
        videoSmartGradeBaselineGrade = baseline
        videoSmartGradeClipID = clipID
        videoSmartGradeDidCommit = false
        videoSmartGradeAnalysis = nil
        videoSmartGradeSelectedProposalID = nil
        isAnalyzingVideoSmartGrade = true
        isVideoSmartGradeSheetPresented = true

        let bounds = baseline.trimRange.resolved(forDuration: durationSeconds)
        let trimStart = bounds.start
        let trimEnd: Double? = durationSeconds > 0 ? bounds.end : nil
        let assetBox = SendableAVAssetBox(asset: asset)

        videoSmartGradeTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let targetAsset = assetBox.asset else { return }
            let analysis = await VideoSmartGradeAnalyzer.analyzeClip(
                clipID: clipID,
                asset: targetAsset,
                trimStartSeconds: trimStart,
                trimEndSeconds: trimEnd,
                baseGrade: baseline
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.videoSmartGradeClipID == clipID,
                      self.isVideoSmartGradeSheetPresented else { return }
                self.isAnalyzingVideoSmartGrade = false
                self.videoSmartGradeAnalysis = analysis
                if let first = analysis.proposals.first {
                    self.selectVideoSmartGradeProposal(first.id)
                } else {
                    self.selectVideoSmartGradeBalanceOnly()
                }
            }
        }
    }

    public func selectVideoSmartGradeBalanceOnly() {
        guard let analysis = videoSmartGradeAnalysis else { return }
        videoSmartGradeSelectedProposalID = "balance"
        applyVideoSmartGradePreview(analysis.balanceGrade)
    }

    public func selectVideoSmartGradeProposal(_ proposalID: String) {
        guard let analysis = videoSmartGradeAnalysis,
              let proposal = analysis.proposals.first(where: { $0.id == proposalID }),
              let preset = VideoFilmLookPreset.preset(id: proposal.presetID) else { return }
        videoSmartGradeSelectedProposalID = proposal.id
        videoSmartGradeIntensity = proposal.defaultIntensity
        let preview = VideoSmartGradePredictor.blendProposal(
            balanceGrade: analysis.balanceGrade,
            preset: preset,
            intensity: videoSmartGradeIntensity,
            preserveBalance: videoSmartGradePreserveBalance
        )
        applyVideoSmartGradePreview(preview)
    }

    public func updateVideoSmartGradeIntensity(_ value: Double) {
        let clamped = min(max(value, 0.0), 1.0)
        videoSmartGradeIntensity = clamped
        reapplySelectedVideoSmartGradeProposal()
    }

    public func toggleVideoSmartGradePreserveBalance() {
        videoSmartGradePreserveBalance.toggle()
        reapplySelectedVideoSmartGradeProposal()
    }

    public func commitVideoSmartGrade() {
        guard videoSmartGradeAnalysis != nil else {
            cancelVideoSmartGrade()
            return
        }
        videoSmartGradeDidCommit = true
        if let analysis = videoSmartGradeAnalysis,
           let selectedID = videoSmartGradeSelectedProposalID,
           selectedID != "balance",
           let proposal = analysis.proposals.first(where: { $0.id == selectedID }) {
            activeVideoFilmLookID = proposal.presetID
            videoFilmLookIntensity = videoSmartGradeIntensity
            videoFilmLookPreserveBalance = videoSmartGradePreserveBalance
            videoFilmLookBaselineGrade = analysis.balanceGrade
        } else {
            activeVideoFilmLookID = nil
            videoFilmLookBaselineGrade = nil
        }
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
        persistActiveProject()
        isVideoSmartGradeSheetPresented = false
        cleanupVideoSmartGradeSession()
        showToast("已应用智能调色方案")
    }

    public func cancelVideoSmartGrade() {
        isVideoSmartGradeSheetPresented = false
        resetVideoSmartGradeState(revertIfNeeded: true)
    }

    public func handleVideoSmartGradeSheetDismissed() {
        if !videoSmartGradeDidCommit {
            resetVideoSmartGradeState(revertIfNeeded: true)
        } else {
            cleanupVideoSmartGradeSession()
        }
    }

    private func reapplySelectedVideoSmartGradeProposal() {
        guard let analysis = videoSmartGradeAnalysis,
              let selectedID = videoSmartGradeSelectedProposalID,
              selectedID != "balance",
              let proposal = analysis.proposals.first(where: { $0.id == selectedID }),
              let preset = VideoFilmLookPreset.preset(id: proposal.presetID) else { return }
        let preview = VideoSmartGradePredictor.blendProposal(
            balanceGrade: analysis.balanceGrade,
            preset: preset,
            intensity: videoSmartGradeIntensity,
            preserveBalance: videoSmartGradePreserveBalance
        )
        applyVideoSmartGradePreview(preview)
    }

    private func applyVideoSmartGradePreview(_ previewGrade: MobileGradeConfiguration) {
        grade = previewGrade
        if let selectedClipID { gradesByClipID[selectedClipID] = grade }
        renderer?.updateGrade(grade)
    }

    private func resetVideoSmartGradeState(revertIfNeeded: Bool) {
        videoSmartGradeTask?.cancel()
        videoSmartGradeTask = nil
        if revertIfNeeded,
           !videoSmartGradeDidCommit,
           let baseline = videoSmartGradeBaselineGrade,
           let clipID = videoSmartGradeClipID {
            gradesByClipID[clipID] = baseline
            if selectedClipID == clipID {
                grade = baseline
                renderer?.updateGrade(baseline)
            }
        }
        isVideoSmartGradeSheetPresented = false
        isAnalyzingVideoSmartGrade = false
        cleanupVideoSmartGradeSession()
    }

    private func cleanupVideoSmartGradeSession() {
        videoSmartGradeTask?.cancel()
        videoSmartGradeTask = nil
        videoSmartGradeAnalysis = nil
        videoSmartGradeSelectedProposalID = nil
        videoSmartGradeBaselineGrade = nil
        videoSmartGradeClipID = nil
        videoSmartGradeDidCommit = false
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
        let analysisQueue = photoAnalysisQueue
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
                let filename = item.filename
                activePhotoSourceData = data
                activePhotoFileExtension = ext
                activeSourceURL = nil
                proxy = try await withCheckedThrowingContinuation { continuation in
                    analysisQueue.async {
                        do {
                            continuation.resume(returning: try engine.decodeProxy(from: data, filename: filename, fileExtension: ext))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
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
                proxy = try await withCheckedThrowingContinuation { continuation in
                    analysisQueue.async {
                        do {
                            continuation.resume(returning: try engine.decodeProxy(from: fileURL))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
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
            clearWhiteBalanceEyedropperState()
            isBeforeAfterHeld = false
            isCroppingPhoto = false

            refreshPhotoPreview()
            schedulePersistActiveProject()
            let clipID = item.id
            let shouldCacheAutoRecipe = (nextGrade.activePresetID == PhotoPreset.autoEnhanceID)
            photoHistogramTask?.cancel()
            photoHistogramTask = Task { [weak self] in
                let result: ([Float], PhotoPresetRecipe?) = await withCheckedContinuation { continuation in
                    analysisQueue.async {
                        let bins = engine.computeHistogram(for: proxy)
                        let autoRecipe = shouldCacheAutoRecipe ? engine.computeAutoEnhanceRecipe(for: proxy) : nil
                        continuation.resume(returning: (bins, autoRecipe))
                    }
                }
                guard let self, !Task.isCancelled, self.selectedClipID == clipID else { return }
                self.activePhotoHistogram = result.0
                if let autoRecipe = result.1 {
                    self.cachedAutoEnhanceRecipe = autoRecipe
                    if self.photoGrade.activePresetID == PhotoPreset.autoEnhanceID {
                        self.activePresetBaseRecipe = autoRecipe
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

    public func updateBeginnerPhotoGrade(_ mutate: (inout PhotoGradeSettings) -> Void) {
        mutate(&photoGrade)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func resetBeginnerPhotoAdjustments() {
        photoGrade.resetBasic()
        photoGrade.bloom = 0
        photoGrade.grain = 0
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
        showToast("已重置画面微调")
    }

    // MARK: - White Balance Eyedropper & Camera Presets

    public var matchedWhiteBalancePreset: PhotoWhiteBalancePreset? {
        PhotoWhiteBalancePreset.matching(
            temperature: photoGrade.temperature,
            tint: photoGrade.tint
        )
    }

    private func clearWhiteBalanceEyedropperState() {
        isSamplingWhiteBalance = false
        whiteBalanceBoundaryWarning = nil
        whiteBalanceBaseCGImage = nil
        whiteBalanceSolveTask?.cancel()
        whiteBalanceSolveTask = nil
        whiteBalanceAutoTask?.cancel()
        whiteBalanceAutoTask = nil
    }

    public func beginWhiteBalanceEyedropper() {
        guard activeAssetType == .photo,
              let proxy = activePhotoProxy else {
            return
        }
        let engine = photoEngine

        if isSamplingWhiteBalance {
            cancelWhiteBalanceEyedropper(restoreSnapshot: true)
            return
        }

        preEyedropperTemperature = photoGrade.temperature
        preEyedropperTint = photoGrade.tint
        whiteBalanceBoundaryWarning = nil
        whiteBalanceSolveTask?.cancel()
        whiteBalanceSolveTask = nil
        whiteBalanceAutoTask?.cancel()
        whiteBalanceAutoTask = nil

        isCroppingPhoto = false
        isPaintingMask = false
        isActivelyBrushingStroke = false
        isBeforeAfterHeld = false
        isSamplingPointColor = false
        isVisualizingPointColorRange = false
        maskOverlayHideTask?.cancel()
        maskOverlayHideTask = nil
        isMaskOverlayVisible = false

        isSamplingWhiteBalance = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()

        let currentGrade = photoGrade
        let clipID = selectedClipID
        let queue = photoRenderQueue
        whiteBalanceBaseCGImage = nil

        whiteBalanceSolveTask = Task { [weak self] in
            let baseBox: SendableCGImageBox = await withCheckedContinuation { continuation in
                queue.async {
                    let img = engine.renderWhiteBalanceBaseCGImage(proxy: proxy, grade: currentGrade)
                    continuation.resume(returning: SendableCGImageBox(image: img))
                }
            }
            guard !Task.isCancelled, let self else { return }
            guard self.isSamplingWhiteBalance, self.selectedClipID == clipID else { return }
            self.whiteBalanceBaseCGImage = baseBox.image
        }
    }

    public func sampleWhiteBalance(at normalizedPoint: CGPoint, triggerHaptic: Bool = true) {
        guard isSamplingWhiteBalance,
              activeAssetType == .photo,
              let proxy = activePhotoProxy else {
            return
        }
        let engine = photoEngine

        let clipID = selectedClipID
        let currentGrade = photoGrade
        let existingBase = SendableCGImageBox(image: whiteBalanceBaseCGImage)
        let queue = photoRenderQueue

        whiteBalanceSolveTask?.cancel()
        whiteBalanceSolveTask = Task { [weak self] in
            let outcome: (baseBox: SendableCGImageBox, result: PhotoWhiteBalanceSampleResult?) = await withCheckedContinuation { continuation in
                queue.async {
                    let baseImage = existingBase.image ?? engine.renderWhiteBalanceBaseCGImage(proxy: proxy, grade: currentGrade)
                    guard let baseImage else {
                        continuation.resume(returning: (SendableCGImageBox(image: nil), nil))
                        return
                    }
                    let solved = engine.solveWhiteBalance(at: normalizedPoint, in: baseImage)
                    continuation.resume(returning: (SendableCGImageBox(image: baseImage), solved))
                }
            }

            guard !Task.isCancelled, let self else { return }
            guard self.isSamplingWhiteBalance, self.selectedClipID == clipID else { return }

            if self.whiteBalanceBaseCGImage == nil {
                self.whiteBalanceBaseCGImage = outcome.baseBox.image
            }
            guard let result = outcome.result else { return }

            self.whiteBalanceBoundaryWarning = result.boundaryWarning
            if result.boundaryWarning != nil {
                if triggerHaptic {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
                return
            }

            self.photoGrade.temperature = result.temperature
            self.photoGrade.tint = result.tint
            if let clipID = self.selectedClipID {
                self.photoGradesByClipID[clipID] = self.photoGrade
            }
            if triggerHaptic {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            self.refreshPhotoPreview()
        }
    }

    public func resetWhiteBalanceToAsShotInEyedropper() {
        whiteBalanceBoundaryWarning = nil
        photoGrade.temperature = 0
        photoGrade.tint = 0
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
    }

    public func confirmWhiteBalanceEyedropper() {
        guard isSamplingWhiteBalance else { return }
        clearWhiteBalanceEyedropperState()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        refreshPhotoPreview()
        commitPhotoParameterEdit()
    }

    public func cancelWhiteBalanceEyedropper(restoreSnapshot: Bool = true) {
        guard isSamplingWhiteBalance else { return }
        let snapshotTemp = preEyedropperTemperature
        let snapshotTint = preEyedropperTint
        clearWhiteBalanceEyedropperState()
        if restoreSnapshot {
            photoGrade.temperature = snapshotTemp
            photoGrade.tint = snapshotTint
            if let selectedClipID {
                photoGradesByClipID[selectedClipID] = photoGrade
            }
        }
        refreshPhotoPreview()
    }

    public func applyWhiteBalancePreset(_ preset: PhotoWhiteBalancePreset) {
        guard activeAssetType == .photo else { return }
        if isSamplingWhiteBalance {
            clearWhiteBalanceEyedropperState()
        }

        if let fixed = preset.fixedParameters {
            whiteBalanceAutoTask?.cancel()
            whiteBalanceAutoTask = nil
            photoGrade.temperature = fixed.temperature
            photoGrade.tint = fixed.tint
            if let selectedClipID {
                photoGradesByClipID[selectedClipID] = photoGrade
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            refreshPhotoPreview()
            commitPhotoParameterEdit()
            return
        }

        guard let proxy = activePhotoProxy else { return }
        let engine = photoEngine
        let clipID = selectedClipID
        let currentGrade = photoGrade
        let queue = photoRenderQueue

        whiteBalanceAutoTask?.cancel()
        whiteBalanceAutoTask = Task { [weak self] in
            let solved: (temperature: Double, tint: Double)? = await withCheckedContinuation { continuation in
                queue.async {
                    guard let baseImage = engine.renderWhiteBalanceBaseCGImage(proxy: proxy, grade: currentGrade) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let wb = engine.solveAutoWhiteBalance(in: baseImage)
                    continuation.resume(returning: wb)
                }
            }
            guard !Task.isCancelled, let self, let solved else { return }
            guard self.selectedClipID == clipID else { return }

            self.photoGrade.temperature = solved.temperature
            self.photoGrade.tint = solved.tint
            if let selectedClipID = self.selectedClipID {
                self.photoGradesByClipID[selectedClipID] = self.photoGrade
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.refreshPhotoPreview()
            self.commitPhotoParameterEdit()
        }
    }

    // MARK: - Photo Lens Correction (Optics)

    public func togglePhotoLensProfileCorrection() {
        photoGrade.lensCorrection.isProfileCorrectionEnabled.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func togglePhotoChromaticAberration() {
        photoGrade.lensCorrection.removeChromaticAberration.toggle()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func selectPhotoLensProfile(id: String?) {
        photoGrade.lensCorrection.selectedProfileID = id
        if id != nil {
            photoGrade.lensCorrection.isProfileCorrectionEnabled = true
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func updateSelectedPhotoLensParameterValue(_ newValue: Double) {
        photoGrade.lensCorrection.setValue(newValue, for: selectedPhotoLensParameter)
        if selectedPhotoLensParameter == .defringe && !photoGrade.lensCorrection.removeChromaticAberration && newValue > 0.5 {
            photoGrade.lensCorrection.removeChromaticAberration = true
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func resetSelectedPhotoLensParameter() {
        photoGrade.lensCorrection.setValue(selectedPhotoLensParameter.defaultValue, for: selectedPhotoLensParameter)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetPhotoLensCorrection() {
        photoGrade.resetLensCorrection()
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public var photoAIDenoiseCoreMLSlotStatus: AIDenoiseCoreMLSlotStatus {
        PhotoAIDenoiseModelRegistry.shared.slotStatus
    }

    public func togglePhotoAIDenoise() {
        photoGrade.aiDenoise.isEnabled.toggle()
        if photoGrade.aiDenoise.isEnabled && photoGrade.aiDenoise.strength <= 0.1 {
            photoGrade.aiDenoise.strength = 35.0
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func setPhotoAIDenoiseEngineMode(_ mode: AIDenoiseEngineMode) {
        guard photoGrade.aiDenoise.engineMode != mode else { return }
        photoGrade.aiDenoise.engineMode = mode
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func updateSelectedPhotoAIDenoiseParameterValue(_ newValue: Double) {
        let param = selectedPhotoAIDenoiseParameter
        let clamped = min(max(newValue, param.range.lowerBound), param.range.upperBound)
        switch param {
        case .strength: photoGrade.aiDenoise.strength = clamped
        case .colorStrength: photoGrade.aiDenoise.colorStrength = clamped
        case .detailPreservation: photoGrade.aiDenoise.detailPreservation = clamped
        case .shadowBoost: photoGrade.aiDenoise.shadowBoost = clamped
        }
        if !photoGrade.aiDenoise.isEnabled && param == .strength && clamped > 0.1 {
            photoGrade.aiDenoise.isEnabled = true
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
    }

    public func resetSelectedPhotoAIDenoiseParameter() {
        let param = selectedPhotoAIDenoiseParameter
        switch param {
        case .strength: photoGrade.aiDenoise.strength = param.defaultValue
        case .colorStrength: photoGrade.aiDenoise.colorStrength = param.defaultValue
        case .detailPreservation: photoGrade.aiDenoise.detailPreservation = param.defaultValue
        case .shadowBoost: photoGrade.aiDenoise.shadowBoost = param.defaultValue
        }
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func resetPhotoAIDenoise() {
        photoGrade.resetAIDenoise()
        photoNoiseAnalysis = nil
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    public func analyzeActivePhotoNoise() {
        guard activeAssetType == .photo, !isAnalyzingPhotoNoise, let proxy = activePhotoProxy else { return }
        isAnalyzingPhotoNoise = true
        let targetClipID = selectedClipID
        let engine = photoEngine
        Task { [weak self] in
            let analysis = await Task.detached(priority: .userInitiated) {
                engine.estimateNoise(for: proxy)
            }.value
            guard let self, self.selectedClipID == targetClipID else { return }
            self.isAnalyzingPhotoNoise = false
            self.photoNoiseAnalysis = analysis
            self.photoGrade.aiDenoise = analysis.recommended
            if let selectedClipID = self.selectedClipID {
                self.photoGradesByClipID[selectedClipID] = self.photoGrade
            }
            self.refreshPhotoPreview()
            self.schedulePersistActiveProject()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.showToast("AI 噪点评估：\(analysis.severityLabel)")
        }
    }

    public func applyPhotoLiquify(_ settings: PhotoLiquifySettings) {
        photoGrade.liquify = settings
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        refreshPhotoPreview()
        schedulePersistActiveProject()
    }

    /// Renders the currently developed photo WITHOUT existing liquify strokes so the Liquify Studio
    /// can apply draft strokes live at 60-120fps without double-warping.
    public func renderBasePhotoForLiquify() -> UIImage? {
        guard let proxy = activePhotoProxy else {
            return activePhotoPreviewImage
        }
        var baseGrade = photoGrade
        baseGrade.liquify = .default
        if let cg = photoEngine.renderPreviewCGImage(
            proxy: proxy,
            grade: baseGrade,
            showOriginal: false,
            applyCrop: true,
            maskImages: activeMaskImages,
            overlayMaskLayerID: nil,
            visualizeRangeSwatchID: nil,
            refineSmartBrushEdges: true
        ) {
            return UIImage(cgImage: cg)
        }
        return activePhotoPreviewImage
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
        if let user = activeUserPresets.first(where: { $0.id == presetID }) {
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
        openSmartEnhanceSheet()
    }

    public func openSmartEnhanceSheet() {
        guard activeAssetType == .photo,
              let proxy = activePhotoProxy,
              let clipID = selectedClipID,
              activePhotoProxyClipID == clipID else {
            return
        }

        smartEnhanceTask?.cancel()
        smartEnhanceThumbnailTask?.cancel()
        smartEnhanceThumbnailTask = nil
        // Preempt background preset thumbnails, neighbor preloads, and histogram work so Smart Enhance runs immediately.
        presetThumbTask?.cancel()
        presetThumbTask = nil
        neighborPreloadTask?.cancel()
        neighborPreloadTask = nil
        photoHistogramTask?.cancel()
        photoHistogramTask = nil

        smartEnhanceOriginalAnalysis = nil
        smartEnhanceSceneOverride = .auto
        smartEnhanceBaselineGrade = photoGrade
        smartEnhanceBaselineBaseRecipe = activePresetBaseRecipe
        smartEnhanceDidCommit = false
        smartEnhanceClipID = clipID

        isSmartEnhanceSheetPresented = true
        isAnalyzingSmartEnhance = true
        smartEnhanceSession = nil
        smartEnhanceSelectedStyleID = nil
        smartEnhanceIntensity = 0.90
        smartEnhanceThumbnails = [:]

        let hasPortraitHint = photoGrade.masks.contains { $0.kind == .people }
        let hasSky = photoGrade.masks.contains { $0.kind == .sky }
        let baselineGrade = photoGrade
        let engine = photoEngine
        let analysisQueue = photoAnalysisQueue

        smartEnhanceTask = Task { @MainActor [weak self] in
            // Watchdog fallback: if Vision portrait detection stalls under GPU/ANE contention, fall back to fast tone/color analysis.
            let fallbackTask = Task { @MainActor [weak vm = self] in
                try? await Task.sleep(for: .seconds(5))
                guard let vm,
                      !Task.isCancelled,
                      vm.isSmartEnhanceSheetPresented,
                      vm.isAnalyzingSmartEnhance,
                      vm.smartEnhanceClipID == clipID,
                      vm.selectedClipID == clipID else { return }
                let fallbackSession: AutoEnhanceSessionResult = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let result = engine.analyzeAndRecommendAutoStyles(
                            for: proxy,
                            hasPortrait: hasPortraitHint,
                            hasSky: hasSky,
                            includePortraitDetection: false
                        )
                        continuation.resume(returning: result)
                    }
                }
                vm.applySmartEnhanceSession(
                    fallbackSession,
                    proxy: proxy,
                    baselineGrade: baselineGrade,
                    clipID: clipID
                )
            }

            let session: AutoEnhanceSessionResult = await withCheckedContinuation { continuation in
                analysisQueue.async {
                    let result = engine.analyzeAndRecommendAutoStyles(
                        for: proxy,
                        hasPortrait: hasPortraitHint,
                        hasSky: hasSky,
                        includePortraitDetection: true
                    )
                    continuation.resume(returning: result)
                }
            }
            fallbackTask.cancel()
            guard let self, !Task.isCancelled else { return }
            self.applySmartEnhanceSession(
                session,
                proxy: proxy,
                baselineGrade: baselineGrade,
                clipID: clipID
            )
        }
    }

    private func applySmartEnhanceSession(
        _ session: AutoEnhanceSessionResult,
        proxy: PhotoProxyPayload,
        baselineGrade: PhotoGradeSettings,
        clipID: UUID
    ) {
        guard isSmartEnhanceSheetPresented,
              isAnalyzingSmartEnhance,
              smartEnhanceClipID == clipID,
              selectedClipID == clipID else { return }
        smartEnhanceOriginalAnalysis = session.analysis
        smartEnhanceSession = session
        smartEnhanceIntensity = session.defaultIntensity
        isAnalyzingSmartEnhance = false
        if let first = session.recommendations.first {
            smartEnhanceSelectedStyleID = first.id
            applySmartEnhancePreview(recommendation: first, intensity: session.defaultIntensity)
        }
        startSmartEnhanceThumbnails(
            for: session.recommendations,
            proxy: proxy,
            baselineGrade: baselineGrade,
            intensity: session.defaultIntensity,
            clipID: clipID
        )
    }

    public func overrideSmartEnhanceScene(_ mode: AutoEnhanceSceneOverride) {
        guard mode != smartEnhanceSceneOverride else { return }
        guard let originalAnalysis = smartEnhanceOriginalAnalysis ?? smartEnhanceSession?.analysis,
              let proxy = activePhotoProxy,
              let clipID = smartEnhanceClipID,
              selectedClipID == clipID else {
            return
        }

        smartEnhanceSceneOverride = mode
        let updatedSession = photoEngine.recomputeRecommendations(
            from: originalAnalysis,
            override: mode
        )
        smartEnhanceSession = updatedSession
        smartEnhanceThumbnails = [:]

        if let first = updatedSession.recommendations.first {
            smartEnhanceSelectedStyleID = first.id
            applySmartEnhancePreview(recommendation: first, intensity: smartEnhanceIntensity)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        startSmartEnhanceThumbnails(
            for: updatedSession.recommendations,
            proxy: proxy,
            baselineGrade: smartEnhanceBaselineGrade ?? photoGrade,
            intensity: smartEnhanceIntensity,
            clipID: clipID
        )
    }

    private func startSmartEnhanceThumbnails(
        for recommendations: [AutoStyleRecommendation],
        proxy: PhotoProxyPayload,
        baselineGrade: PhotoGradeSettings,
        intensity: Double,
        clipID: UUID
    ) {
        smartEnhanceThumbnailTask?.cancel()
        let engine = photoEngine
        let analysisQueue = photoAnalysisQueue
        smartEnhanceThumbnailTask = Task { @MainActor [weak self] in
            let baseBox: SendableCIImageBox = await withCheckedContinuation { continuation in
                analysisQueue.async {
                    continuation.resume(returning: SendableCIImageBox(image: engine.makePresetPreviewBase(from: proxy, maxLongEdge: 220)))
                }
            }
            for rec in recommendations {
                guard let self, !Task.isCancelled else { return }
                var previewGrade = baselineGrade
                previewGrade.applyPresetRecipe(
                    rec.synthesizedRecipe,
                    presetID: PhotoPreset.autoEnhanceID,
                    intensity: intensity
                )
                let gradeSnapshot = previewGrade
                let box: SendableCGImageBox = await withCheckedContinuation { continuation in
                    analysisQueue.async {
                        let rendered = baseBox.image.flatMap { engine.renderPresetThumbnailCGImage(baseCI: $0, grade: gradeSnapshot) }
                        continuation.resume(returning: SendableCGImageBox(image: rendered))
                    }
                }
                guard !Task.isCancelled,
                      self.isSmartEnhanceSheetPresented,
                      self.smartEnhanceClipID == clipID,
                      let cgImage = box.image else { continue }
                self.smartEnhanceThumbnails[rec.id] = UIImage(cgImage: cgImage)
            }
        }
    }

    public func selectSmartEnhanceStyle(_ styleID: String) {
        guard let recommendation = smartEnhanceSession?.recommendations.first(where: { $0.id == styleID }) else {
            return
        }
        smartEnhanceSelectedStyleID = styleID
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        applySmartEnhancePreview(recommendation: recommendation, intensity: smartEnhanceIntensity)
    }

    public func updateSmartEnhanceIntensity(_ value: Double) {
        let clamped = min(max(value, 0.0), 1.0)
        smartEnhanceIntensity = clamped
        guard let selectedID = smartEnhanceSelectedStyleID,
              let recommendation = smartEnhanceSession?.recommendations.first(where: { $0.id == selectedID }) else {
            return
        }
        applySmartEnhancePreview(recommendation: recommendation, intensity: clamped)
    }

    public func commitSmartEnhance() {
        guard let selectedID = smartEnhanceSelectedStyleID,
              let recommendation = smartEnhanceSession?.recommendations.first(where: { $0.id == selectedID }) else {
            cancelSmartEnhance()
            return
        }
        smartEnhanceDidCommit = true
        if let clipID = smartEnhanceClipID ?? selectedClipID {
            aiGovernance.noteAIRecommendationApplied(clipID: clipID, grade: photoGrade)
        }
        cachedAutoEnhanceRecipe = recommendation.synthesizedRecipe
        activePresetBaseRecipe = recommendation.synthesizedRecipe
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("已应用「\(recommendation.name)」")
        isSmartEnhanceSheetPresented = false
        cleanupSmartEnhanceSession()
    }

    // MARK: - P2 Personal Style Model Inference & Closed-Loop Application

    public func recommendedPersonalStyleModelForCurrentPhoto() -> (model: PersonalStyleModel, score: Double)? {
        guard activeAssetType == .photo, !aiGovernance.personalModels.isEmpty else { return nil }
        let filename = selectedMediaItem?.filename ?? "photo.\(activePhotoFileExtension)"
        let (tone, context) = aiGovernance.buildToneAndContext(
            filename: filename,
            captureDate: selectedMediaItem?.captureDate,
            beforeHistogram64: activePhotoHistogram,
            analysisProfile: smartEnhanceOriginalAnalysis,
            currentGrade: photoGrade
        )
        return PersonalStyleTrainer.matchBestModel(
            for: tone,
            context: context,
            among: aiGovernance.personalModels
        )
    }

    public func applyPersonalStyleModel(
        _ model: PersonalStyleModel,
        intensity: Double,
        applyBeautyBody: Bool
    ) {
        guard activeAssetType == .photo, let clipID = selectedClipID else { return }
        let filename = selectedMediaItem?.filename ?? "photo.\(activePhotoFileExtension)"
        let (tone, context) = aiGovernance.buildToneAndContext(
            filename: filename,
            captureDate: selectedMediaItem?.captureDate,
            beforeHistogram64: activePhotoHistogram,
            analysisProfile: smartEnhanceOriginalAnalysis,
            currentGrade: photoGrade
        )
        let prediction = PersonalStyleTrainer.predictGrade(
            using: model,
            for: tone,
            context: context,
            intensity: intensity
        )
        let updated = PersonalStyleTrainer.applyPrediction(
            prediction,
            to: photoGrade,
            applyBeautyBody: applyBeautyBody
        )
        photoGrade = updated
        photoGradesByClipID[clipID] = updated
        refreshPhotoPreview()
        schedulePersistActiveProject()
        aiGovernance.noteAIRecommendationApplied(clipID: clipID, grade: updated)
        showToast("已应用个人模型「\(model.name)」· \(prediction.matchedContextSummary)")
    }

    // MARK: - P8 Imagen-Style Batch AI Retouching Loop

    public func isPhotoAIRetouched(id: UUID) -> Bool {
        effectivePhotoGrade(for: id).activePresetID?.hasPrefix("personal-ai:") == true
    }

    public var batchAIRetouchOverallProgress: Double {
        guard batchAIRetouchTotalCount > 0 else { return 0 }
        return min(max(Double(batchAIRetouchCurrentIndex) / Double(batchAIRetouchTotalCount), 0), 1)
    }

    public func cancelBatchAIRetouch() {
        batchAIRetouchTask?.cancel()
        batchAIRetouchTask = nil
        isBatchAIRetouching = false
        batchAIRetouchStatusText = ""
    }

    public func dismissBatchAIRetouchSummary() {
        batchAIRetouchCompletedSummary = nil
    }

    public func runBatchPersonalStyleRetouch(
        itemIDs: Set<UUID>,
        modelID: UUID?,
        intensity: Double = 1.0,
        preserveGeometry: Bool = true,
        applyBeautyBody: Bool = false
    ) {
        guard !isBatchAIRetouching else { return }
        let models = aiGovernance.personalModels
        guard !models.isEmpty else {
            showToast("暂无已训练的个人风格模型，请先在「AI 风格中心」训练或同步模型")
            return
        }
        let targets = mediaItems.filter {
            itemIDs.contains($0.id) && $0.assetType == .photo && $0.availability == .available
        }
        guard !targets.isEmpty else {
            showToast("没有可批量 AI 修图的在线照片")
            return
        }

        aiGovernance.refreshBudgetSnapshot()
        if aiGovernance.budgetSnapshot.status.shouldAutoDisableAI {
            showToast("设备当前算力/温控受限，已暂停批量 AI 修图以防止卡顿")
            return
        }

        let clampedIntensity = min(max(intensity, 0.0), 1.0)
        let explicitModel = modelID.flatMap { id in models.first(where: { $0.id == id }) }
        isBatchAIRetouching = true
        batchAIRetouchCurrentIndex = 0
        batchAIRetouchTotalCount = targets.count
        batchAIRetouchStatusText = "正在准备批量 AI 修图…"
        batchAIRetouchCompletedSummary = nil

        batchAIRetouchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var succeeded = 0
            var activePhotoTouched = false
            let thermalThrottleNs: UInt64 = (self.aiGovernance.budgetSnapshot.telemetry.thermalLevel == .serious || self.aiGovernance.budgetSnapshot.telemetry.thermalLevel == .critical) ? 25_000_000 : 0

            for (index, item) in targets.enumerated() {
                if Task.isCancelled { break }
                self.batchAIRetouchCurrentIndex = index + 1
                self.batchAIRetouchStatusText = "正在 AI 修图 (\(index + 1)/\(targets.count))：\(item.filename)"

                let existingGrade = self.effectivePhotoGrade(for: item.id)
                let thumbBox = SendableUIImageBox(image: self.thumbnails[item.id] ?? self.developPreviewCache[item.id])
                let hist64: [Float] = await withCheckedContinuation { continuation in
                    self.photoAnalysisQueue.async {
                        continuation.resume(returning: Self.computeFastLumaHistogram64(from: thumbBox.image?.cgImage))
                    }
                }
                if Task.isCancelled { break }

                let (tone, context) = self.aiGovernance.buildToneAndContext(
                    filename: item.filename,
                    captureDate: item.captureDate,
                    beforeHistogram64: hist64,
                    analysisProfile: nil,
                    currentGrade: existingGrade
                )
                let chosenModel = explicitModel
                    ?? PersonalStyleTrainer.matchBestModel(for: tone, context: context, among: models)?.model
                    ?? models[0]

                let prediction = PersonalStyleTrainer.predictGrade(
                    using: chosenModel,
                    for: tone,
                    context: context,
                    intensity: clampedIntensity
                )
                var updated = PersonalStyleTrainer.applyPrediction(
                    prediction,
                    to: existingGrade,
                    applyBeautyBody: applyBeautyBody
                )
                if preserveGeometry {
                    updated.crop = existingGrade.crop
                    updated.cropAspect = existingGrade.cropAspect
                    updated.rotationQuarterTurns = existingGrade.rotationQuarterTurns
                    if !applyBeautyBody {
                        updated.liquify = existingGrade.liquify
                    }
                }

                self.photoGradesByClipID[item.id] = updated
                if item.id == self.selectedClipID && self.activeAssetType == .photo {
                    self.photoGrade = updated
                    activePhotoTouched = true
                }
                self.aiGovernance.noteAIRecommendationApplied(clipID: item.id, grade: updated)
                succeeded += 1

                if thermalThrottleNs > 0 {
                    try? await Task.sleep(nanoseconds: thermalThrottleNs)
                } else if index % 4 == 3 {
                    await Task.yield()
                }
            }

            let wasCancelled = Task.isCancelled
            self.isBatchAIRetouching = false
            self.batchAIRetouchTask = nil
            self.batchAIRetouchStatusText = ""

            if activePhotoTouched {
                self.refreshPhotoPreview()
            }
            if succeeded > 0 {
                self.persistActiveProject()
                let modelLabel = explicitModel?.name ?? "自动匹配风格"
                let summary = wasCancelled
                    ? "已取消：已完成 \(succeeded)/\(targets.count) 张 AI 修图"
                    : "已完成 \(succeeded) 张照片 AI 修图（\(modelLabel)）"
                self.batchAIRetouchCompletedSummary = summary
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.showToast(summary)
            }
        }
    }

    private nonisolated static func computeFastLumaHistogram64(from cgImage: CGImage?) -> [Float] {
        guard let cgImage else { return [] }
        let size = 64
        var pixels = [UInt8](repeating: 0, count: size * size)
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return []
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
        var bins = [Float](repeating: 0, count: 64)
        let invTotal = 1.0 / Float(size * size)
        for v in pixels {
            bins[Int(v >> 2)] += invTotal
        }
        return bins
    }

    public func cancelSmartEnhance() {
        revertSmartEnhanceBaseline()
        isSmartEnhanceSheetPresented = false
        cleanupSmartEnhanceSession()
    }

    public func handleSmartEnhanceSheetDismissed() {
        if !smartEnhanceDidCommit {
            revertSmartEnhanceBaseline()
        }
        cleanupSmartEnhanceSession()
    }

    private func applySmartEnhancePreview(recommendation: AutoStyleRecommendation, intensity: Double) {
        guard let clipID = smartEnhanceClipID, selectedClipID == clipID else { return }
        let clamped = min(max(intensity, 0.0), 1.0)
        var next = smartEnhanceBaselineGrade ?? photoGrade
        next.applyPresetRecipe(
            recommendation.synthesizedRecipe,
            presetID: PhotoPreset.autoEnhanceID,
            intensity: clamped
        )
        photoGrade = next
        photoGradesByClipID[clipID] = next
        activePresetBaseRecipe = recommendation.synthesizedRecipe
        refreshPhotoPreview()
    }

    private func revertSmartEnhanceBaseline() {
        guard let baseline = smartEnhanceBaselineGrade,
              let clipID = smartEnhanceClipID else { return }
        photoGradesByClipID[clipID] = baseline
        if selectedClipID == clipID {
            photoGrade = baseline
            activePresetBaseRecipe = smartEnhanceBaselineBaseRecipe
            refreshPhotoPreview()
        }
    }

    private func resetSmartEnhanceState(revertIfNeeded: Bool) {
        if revertIfNeeded && isSmartEnhanceSheetPresented && !smartEnhanceDidCommit {
            revertSmartEnhanceBaseline()
        }
        isSmartEnhanceSheetPresented = false
        cleanupSmartEnhanceSession()
    }

    private func cleanupSmartEnhanceSession() {
        smartEnhanceTask?.cancel()
        smartEnhanceTask = nil
        smartEnhanceThumbnailTask?.cancel()
        smartEnhanceThumbnailTask = nil
        smartEnhanceOriginalAnalysis = nil
        smartEnhanceSceneOverride = .auto
        isAnalyzingSmartEnhance = false
        smartEnhanceSession = nil
        smartEnhanceSelectedStyleID = nil
        smartEnhanceThumbnails = [:]
        smartEnhanceBaselineGrade = nil
        smartEnhanceBaselineBaseRecipe = nil
        smartEnhanceClipID = nil
        smartEnhanceDidCommit = false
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
        guard let idx = userPresets.firstIndex(where: { $0.id == id }) else { return }
        userPresets[idx].isDeleted = true
        userPresets[idx].updatedAt = Date()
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

    public func reloadUserPresets() {
        userPresets = PhotoPresetStore.loadUserPresets()
        generatePresetThumbnailsIfNeeded(force: true)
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
        let userIDs = activeUserPresets.map(\.id).joined(separator: ",")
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
        let analysisQueue = photoAnalysisQueue
        let rotationTurns = photoGrade.rotationQuarterTurns
        let cropAspect = photoGrade.cropAspect
        let builtIns = builtInPresets
        let customPresets = activeUserPresets
        let existingAuto = cachedAutoEnhanceRecipe

        let worker = Task { @MainActor [weak self] in
            let prep: (SendableCIImageBox, PhotoPresetRecipe) = await withCheckedContinuation { continuation in
                analysisQueue.async {
                    let baseCI = engine.makePresetPreviewBase(from: proxy, maxLongEdge: 140)
                    let autoRecipe = existingAuto ?? engine.computeAutoEnhanceRecipe(for: proxy)
                    continuation.resume(returning: (SendableCIImageBox(image: baseCI), autoRecipe))
                }
            }
            let baseBox = prep.0
            let autoRecipe = prep.1

            guard let self,
                  !Task.isCancelled,
                  self.selectedClipID == clipID,
                  self.activePhotoProxyClipID == clipID else { return }
            self.cachedAutoEnhanceRecipe = autoRecipe
            if self.photoGrade.activePresetID == PhotoPreset.autoEnhanceID {
                self.activePresetBaseRecipe = autoRecipe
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
                guard !Task.isCancelled,
                      self.selectedClipID == clipID,
                      self.activePhotoProxyClipID == clipID,
                      self.presetThumbnailSignature == sig else { return }
                let jobGrade = job.grade
                let cgBox: SendableCGImageBox = await withCheckedContinuation { continuation in
                    analysisQueue.async {
                        let rendered = baseBox.image.flatMap { engine.renderPresetThumbnailCGImage(baseCI: $0, grade: jobGrade) }
                        continuation.resume(returning: SendableCGImageBox(image: rendered))
                    }
                }
                guard !Task.isCancelled,
                      self.selectedClipID == clipID,
                      self.activePhotoProxyClipID == clipID,
                      self.presetThumbnailSignature == sig,
                      let cg = cgBox.image else { continue }
                self.presetThumbnails[job.id] = UIImage(cgImage: cg)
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
            if isSamplingWhiteBalance {
                cancelWhiteBalanceEyedropper(restoreSnapshot: true)
            }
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
        if tab != .basic && isSamplingWhiteBalance {
            cancelWhiteBalanceEyedropper(restoreSnapshot: true)
        }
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
            if isSamplingWhiteBalance {
                cancelWhiteBalanceEyedropper(restoreSnapshot: true)
            }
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
        if isSamplingWhiteBalance {
            cancelWhiteBalanceEyedropper(restoreSnapshot: true)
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

    public func renamePhotoMask(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = photoGrade.masks.firstIndex(where: { $0.id == id }) else { return }
        photoGrade.masks[idx].name = trimmed
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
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
            if isSamplingWhiteBalance {
                cancelWhiteBalanceEyedropper(restoreSnapshot: true)
            }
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

    public func addMaskSmartBoxStroke(from startPoint: MaskNormalizedPoint, to endPoint: MaskNormalizedPoint) {
        guard let idx = photoGrade.masks.firstIndex(where: { $0.id == selectedMaskID }) else { return }
        let minX = min(startPoint.x, endPoint.x)
        let maxX = max(startPoint.x, endPoint.x)
        let minY = min(startPoint.y, endPoint.y)
        let maxY = max(startPoint.y, endPoint.y)
        guard (maxX - minX) >= 0.015 || (maxY - minY) >= 0.015 else { return }

        let stroke = PhotoMaskStroke(
            mode: brushMode,
            style: .smartBox,
            points: [
                MaskNormalizedPoint(x: minX, y: minY),
                MaskNormalizedPoint(x: maxX, y: maxY)
            ],
            radius: brushRadius,
            feather: brushFeather,
            tolerance: brushTolerance,
            seedColorRGB: nil
        )
        photoGrade.masks[idx].strokes.append(stroke)
        if let selectedClipID {
            photoGradesByClipID[selectedClipID] = photoGrade
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isActivelyBrushingStroke = false
        isMaskOverlayVisible = true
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
            !isSamplingWhiteBalance &&
            visualizeID == nil &&
            isEditingPhotoMasks &&
            (isMaskOverlayVisible || isPaintingMask)
        ) ? selectedMaskID : nil

        let canShowClippingOverlay = isPhotoHistogramVisible &&
            !isCroppingPhoto &&
            !isSamplingPointColor &&
            !isSamplingWhiteBalance &&
            !isPaintingMask &&
            visualizeID == nil &&
            overlayLayerID == nil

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
            refineSmartBrushEdges: !isActivelyBrushingStroke,
            computeHistogram: isPhotoHistogramVisible,
            showShadowClipping: canShowClippingOverlay && showShadowClippingWarning,
            showHighlightClipping: canShowClippingOverlay && showHighlightClippingWarning
        )
        enqueuePhotoRender(request)
    }

    public func togglePhotoHistogram() {
        isPhotoHistogramVisible.toggle()
        UserDefaults.standard.set(isPhotoHistogramVisible, forKey: "veyo.photo.histogramVisible")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !isPhotoHistogramVisible {
            let hadWarning = showShadowClippingWarning || showHighlightClippingWarning
            showShadowClippingWarning = false
            showHighlightClippingWarning = false
            if hadWarning, activeAssetType == .photo, activePhotoProxy != nil {
                refreshPhotoPreview()
            }
        } else if activeAssetType == .photo, activePhotoProxy != nil {
            refreshPhotoPreview()
        }
    }

    public func toggleShadowClippingWarning() {
        showShadowClippingWarning.toggle()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if activeAssetType == .photo, activePhotoProxy != nil {
            refreshPhotoPreview()
        }
    }

    public func toggleHighlightClippingWarning() {
        showHighlightClippingWarning.toggle()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if activeAssetType == .photo, activePhotoProxy != nil {
            refreshPhotoPreview()
        }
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
                let result: SendablePhotoRenderResult = await withCheckedContinuation { continuation in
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
                        let histogram: PhotoRGBHistogram? = (nextRequest.computeHistogram && cg != nil)
                            ? engine.computeRGBHistogram(from: cg!, bins: 64)
                            : nil
                        let displayCG: CGImage?
                        if let cg, (nextRequest.showShadowClipping || nextRequest.showHighlightClipping) {
                            displayCG = engine.applyClippingOverlay(
                                to: cg,
                                showShadowClipping: nextRequest.showShadowClipping,
                                showHighlightClipping: nextRequest.showHighlightClipping
                            ) ?? cg
                        } else {
                            displayCG = cg
                        }
                        continuation.resume(returning: SendablePhotoRenderResult(
                            image: displayCG,
                            cleanImage: cg,
                            histogram: histogram
                        ))
                    }
                }
                if let clipID = nextRequest.clipID, self.selectedClipID == clipID, let displayCG = result.image {
                    self.activePhotoPreviewImage = UIImage(cgImage: displayCG)
                    if let histogram = result.histogram {
                        self.activePhotoRGBHistogram = histogram
                    }
                    if !nextRequest.showOriginal &&
                        nextRequest.applyCrop &&
                        nextRequest.overlayMaskLayerID == nil &&
                        nextRequest.visualizeRangeSwatchID == nil,
                       let cleanCG = result.cleanImage {
                        self.storeDevelopPreview(UIImage(cgImage: cleanCG), for: clipID)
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
        if activeTab == .workspace {
            pauseWorkspacePlayback()
            switchTab(to: .export)
            return
        }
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
        let exportClipID = selectedClipID
        let exportFilename = selectedMediaItem?.filename ?? "\(safeBase).\(activePhotoFileExtension)"
        let exportCaptureDate = selectedMediaItem?.captureDate
        let exportBeforeHist = activePhotoHistogram
        let exportAfterHist = activePhotoRGBHistogram.luma
        let exportAnalysis = smartEnhanceOriginalAnalysis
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
                if let exportClipID {
                    aiGovernance.capturePhotoSampleIfPermitted(
                        clipID: exportClipID,
                        filename: exportFilename,
                        captureDate: exportCaptureDate,
                        beforeHistogram64: exportBeforeHist,
                        afterHistogram64: exportAfterHist,
                        analysisProfile: exportAnalysis,
                        finalGrade: snapshotGrade
                    )
                }
            } catch is CancellationError {
                exportErrorMessage = "导出已取消。"
            } catch {
                exportErrorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }

    private func captureCurrentPhotoStyleSampleIfEligible(clipID: UUID?) {
        guard let clipID, activeAssetType == .photo else { return }
        let filename = selectedMediaItem?.filename ?? "photo.\(activePhotoFileExtension)"
        aiGovernance.capturePhotoSampleIfPermitted(
            clipID: clipID,
            filename: filename,
            captureDate: selectedMediaItem?.captureDate,
            beforeHistogram64: activePhotoHistogram,
            afterHistogram64: activePhotoRGBHistogram.luma,
            analysisProfile: smartEnhanceOriginalAnalysis,
            finalGrade: photoGrade
        )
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

    // MARK: - Pipelined Memory-Safe Batch Export (Export Tab)

    private struct BatchPhotoExportJob: Sendable {
        let offset: Int
        let item: MediaBinItem
        let outURL: URL
        let grade: PhotoGradeSettings
        let isActiveItem: Bool
        let aiMaskKinds: [PhotoMaskKind]
        let preloadedMasks: SendableMaskSetBox
    }

    private struct BatchPhotoExportOutcome: Sendable {
        let offset: Int
        let filename: String
        let outputURL: URL?
        let errorMessage: String?
        let cancelled: Bool
    }

    /// Adaptive photo batch concurrency: 2 overlapping RAW workers on >=6GB devices under nominal/fair thermals; 1 otherwise.
    private func recommendedPhotoBatchExportConcurrency() -> Int {
        let processInfo = ProcessInfo.processInfo
        let ramGB = Double(processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        let thermal = processInfo.thermalState
        if ramGB >= 5.5 && !processInfo.isLowPowerModeEnabled && (thermal == .nominal || thermal == .fair) {
            return 2
        }
        return 1
    }

    public func startBatchExport(itemIDs: [UUID], destination: BatchExportDestination) {
        guard !isBatchExporting, !isExporting else { return }

        if isPlaying {
            pause()
        }
        // Preempt background preview/thumbnail work so batch export gets full I/O and GPU throughput.
        neighborPreloadTask?.cancel()
        neighborPreloadTask = nil
        presetThumbTask?.cancel()
        presetThumbTask = nil
        photoHistogramTask?.cancel()
        photoHistogramTask = nil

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
        let exportQueue = photoExportQueue
        let activeRenderer = renderer

        batchExportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var succeededCount = 0
            var failedCount = 0
            var errorNotes: [String] = []
            var orderedShareEntries: [(offset: Int, url: URL)] = []
            var wasCancelled = false
            var completedItems = 0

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

            // Commit completed photos to Photos in chunks of 8 to cut Photos daemon IPC overhead while capping temp disk use.
            let photoLibraryCommitChunkSize = 8
            var pendingPhotoLibrarySaves: [(url: URL, filename: String)] = []

            @MainActor func flushPendingPhotoLibrarySaves() async {
                guard !pendingPhotoLibrarySaves.isEmpty else { return }
                let chunk = pendingPhotoLibrarySaves
                pendingPhotoLibrarySaves.removeAll(keepingCapacity: true)
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        for entry in chunk {
                            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: entry.url)
                        }
                    }
                    succeededCount += chunk.count
                    for entry in chunk {
                        try? FileManager.default.removeItem(at: entry.url)
                    }
                } catch {
                    // Fallback to per-item save if a single corrupt temp file fails the chunk transaction.
                    for entry in chunk {
                        do {
                            try await PHPhotoLibrary.shared().performChanges {
                                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: entry.url)
                            }
                            succeededCount += 1
                        } catch {
                            failedCount += 1
                            errorNotes.append("\(entry.filename)：\(error.localizedDescription)")
                        }
                        try? FileManager.default.removeItem(at: entry.url)
                    }
                }
            }

            var cursor = 0
            while cursor < targets.count {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }

                if targets[cursor].assetType == .photo {
                    // Collect contiguous photo run for bounded pipelined export.
                    var photoRun: [(offset: Int, item: MediaBinItem)] = []
                    while cursor < targets.count && targets[cursor].assetType == .photo {
                        photoRun.append((offset: cursor, item: targets[cursor]))
                        cursor += 1
                    }

                    var jobs: [BatchPhotoExportJob] = []
                    jobs.reserveCapacity(photoRun.count)
                    for entry in photoRun {
                        let baseName = (entry.item.filename as NSString).deletingPathExtension
                        let safeBase = baseName.isEmpty ? "Veyo_Asset_\(entry.offset + 1)" : baseName
                        let outURL = batchDir.appendingPathComponent("\(entry.offset + 1)_\(safeBase)_Veyo.\(photoFormat.fileExtension)")
                        let itemGrade = self.effectivePhotoGrade(for: entry.item.id)
                        let isActiveItem = (entry.item.id == self.selectedClipID && self.activeAssetType == .photo)
                        let aiMaskKinds = Array(Set(itemGrade.masks.map(\.kind))).filter { $0 != .brush }
                        var preloadedMaskBox = SendableMaskSetBox(masks: [:], overlay: nil)
                        if isActiveItem {
                            await self.ensurePhotoMasksLoaded()
                            preloadedMaskBox = SendableMaskSetBox(masks: self.activeMaskImages, overlay: nil)
                        }
                        jobs.append(BatchPhotoExportJob(
                            offset: entry.offset,
                            item: entry.item,
                            outURL: outURL,
                            grade: itemGrade,
                            isActiveItem: isActiveItem,
                            aiMaskKinds: aiMaskKinds,
                            preloadedMasks: preloadedMaskBox
                        ))
                    }

                    var nextJobIndex = 0
                    await withTaskGroup(of: BatchPhotoExportOutcome.self) { group in
                        @MainActor func enqueueNextJobIfAvailable() {
                            guard nextJobIndex < jobs.count, !Task.isCancelled else { return }
                            let job = jobs[nextJobIndex]
                            nextJobIndex += 1
                            self.batchExportCurrentFilename = job.item.filename
                            if self.batchExportCurrentItemFraction < 0.12 {
                                self.batchExportCurrentItemFraction = 0.12
                            }

                            group.addTask { [weak vm = self] in
                                if Task.isCancelled {
                                    return BatchPhotoExportOutcome(
                                        offset: job.offset,
                                        filename: job.item.filename,
                                        outputURL: nil,
                                        errorMessage: nil,
                                        cancelled: true
                                    )
                                }

                                var fetchedDataBox: SendableImageDataBox?
                                if let localID = job.item.photoLocalIdentifier {
                                    if let strongSelf = vm {
                                        fetchedDataBox = await strongSelf.fetchPhotoImageData(localIdentifier: localID)
                                    }
                                }

                                if Task.isCancelled {
                                    return BatchPhotoExportOutcome(
                                        offset: job.offset,
                                        filename: job.item.filename,
                                        outputURL: nil,
                                        errorMessage: nil,
                                        cancelled: true
                                    )
                                }

                                let sourceData = fetchedDataBox?.data
                                let sourceURL = job.item.photoLocalIdentifier == nil ? job.item.url : nil
                                let fileExt = (job.item.filename as NSString).pathExtension
                                let tempMaskKey = "batch-\(job.item.id.uuidString)"

                                do {
                                    let resultURL: URL = try await withCheckedThrowingContinuation { continuation in
                                        exportQueue.async {
                                            do {
                                                let url: URL = try autoreleasepool {
                                                    if let sourceURL, !FileManager.default.fileExists(atPath: sourceURL.path) {
                                                        throw PhotoEngineError.unreadableImage(job.item.filename)
                                                    }
                                                    if job.item.photoLocalIdentifier != nil && sourceData == nil {
                                                        throw PhotoEngineError.unreadableImage(job.item.filename)
                                                    }

                                                    var resolvedMasks = job.preloadedMasks.masks
                                                    if !job.isActiveItem && !job.aiMaskKinds.isEmpty {
                                                        let tempProxy: PhotoProxyPayload
                                                        if let sourceData {
                                                            tempProxy = try engine.decodeProxy(from: sourceData, filename: job.item.filename, fileExtension: fileExt)
                                                        } else if let sourceURL {
                                                            tempProxy = try engine.decodeProxy(from: sourceURL)
                                                        } else {
                                                            throw PhotoEngineError.unreadableImage(job.item.filename)
                                                        }
                                                        for kind in job.aiMaskKinds {
                                                            if let mask = try engine.generateMask(kind: kind, proxy: tempProxy, cacheKey: tempMaskKey) {
                                                                resolvedMasks[kind] = mask
                                                            }
                                                        }
                                                    }

                                                    defer {
                                                        if !job.isActiveItem {
                                                            engine.removeCachedMasks(cacheKey: tempMaskKey)
                                                        }
                                                        engine.clearBrushMaskCache()
                                                    }

                                                    let exported: PhotoExportResult
                                                    if let sourceData {
                                                        exported = try engine.exportFullResolution(
                                                            fromData: sourceData,
                                                            filename: job.item.filename,
                                                            fileExtension: fileExt,
                                                            grade: job.grade,
                                                            configuration: configSnapshot,
                                                            outputURL: job.outURL,
                                                            maskImages: resolvedMasks
                                                        )
                                                    } else if let sourceURL {
                                                        exported = try engine.exportFullResolution(
                                                            fromURL: sourceURL,
                                                            grade: job.grade,
                                                            configuration: configSnapshot,
                                                            outputURL: job.outURL,
                                                            maskImages: resolvedMasks
                                                        )
                                                    } else {
                                                        throw PhotoEngineError.unreadableImage(job.item.filename)
                                                    }
                                                    return exported.outputURL
                                                }
                                                continuation.resume(returning: url)
                                            } catch {
                                                continuation.resume(throwing: error)
                                            }
                                        }
                                    }
                                    return BatchPhotoExportOutcome(
                                        offset: job.offset,
                                        filename: job.item.filename,
                                        outputURL: resultURL,
                                        errorMessage: nil,
                                        cancelled: false
                                    )
                                } catch is CancellationError {
                                    try? FileManager.default.removeItem(at: job.outURL)
                                    return BatchPhotoExportOutcome(
                                        offset: job.offset,
                                        filename: job.item.filename,
                                        outputURL: nil,
                                        errorMessage: nil,
                                        cancelled: true
                                    )
                                } catch {
                                    try? FileManager.default.removeItem(at: job.outURL)
                                    return BatchPhotoExportOutcome(
                                        offset: job.offset,
                                        filename: job.item.filename,
                                        outputURL: nil,
                                        errorMessage: error.localizedDescription,
                                        cancelled: false
                                    )
                                }
                            }
                        }

                        let initialConcurrency = self.recommendedPhotoBatchExportConcurrency()
                        var inFlight = 0
                        while inFlight < initialConcurrency && nextJobIndex < jobs.count {
                            enqueueNextJobIfAvailable()
                            inFlight += 1
                        }

                        while let outcome = await group.next() {
                            inFlight = max(0, inFlight - 1)
                            if outcome.cancelled {
                                wasCancelled = true
                                group.cancelAll()
                                continue
                            }
                            completedItems += 1
                            self.batchExportCurrentIndex = min(targets.count, completedItems)
                            self.batchExportCurrentFilename = outcome.filename
                            self.batchExportCurrentItemFraction = 1.0

                            if let outURL = outcome.outputURL {
                                if destination == .photoLibrary {
                                    pendingPhotoLibrarySaves.append((url: outURL, filename: outcome.filename))
                                    if pendingPhotoLibrarySaves.count >= photoLibraryCommitChunkSize {
                                        await flushPendingPhotoLibrarySaves()
                                    }
                                } else {
                                    orderedShareEntries.append((offset: outcome.offset, url: outURL))
                                    succeededCount += 1
                                }
                            } else if let msg = outcome.errorMessage {
                                failedCount += 1
                                errorNotes.append("\(outcome.filename)：\(msg)")
                            }

                            if Task.isCancelled {
                                wasCancelled = true
                                group.cancelAll()
                                continue
                            }

                            // Dynamically adapt concurrency to live thermal/power state mid-batch.
                            let targetConcurrency = self.recommendedPhotoBatchExportConcurrency()
                            while inFlight < targetConcurrency && nextJobIndex < jobs.count && !Task.isCancelled {
                                enqueueNextJobIfAvailable()
                                inFlight += 1
                            }
                        }
                    }

                    if destination == .photoLibrary {
                        await flushPendingPhotoLibrarySaves()
                    }
                    engine.clearTransientCaches()
                    if wasCancelled { break }
                } else {
                    let offset = cursor
                    let item = targets[offset]
                    cursor += 1

                    self.batchExportCurrentIndex = min(targets.count, completedItems + 1)
                    self.batchExportCurrentFilename = item.filename
                    self.batchExportCurrentItemFraction = 0.05

                    let baseName = (item.filename as NSString).deletingPathExtension
                    let safeBase = baseName.isEmpty ? "Veyo_Asset_\(offset + 1)" : baseName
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
                            orderedShareEntries.append((offset: offset, url: exportedURL))
                        }
                        completedItems += 1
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
                        completedItems += 1
                        failedCount += 1
                        errorNotes.append("\(item.filename)：\(error.localizedDescription)")
                    }
                }
            }

            if destination == .photoLibrary {
                await flushPendingPhotoLibrarySaves()
            }
            engine.clearTransientCaches()

            let shareURLs = orderedShareEntries.sorted { $0.offset < $1.offset }.map(\.url)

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

    // MARK: - Workspace Multi-Clip Timeline

    public var workspaceMediaCandidates: [MediaBinItem] {
        mediaItems.filter { item in
            guard item.availability == .available else { return false }
            if item.assetType == .photo { return true }
            return item.containerKind != .canonCRM
        }
    }

    public var selectedWorkspaceClip: WorkspaceTimelineClip? {
        guard let id = selectedWorkspaceClipID else { return nil }
        return workspaceTimeline.clips.first(where: { $0.id == id })
    }

    public var canUndoWorkspace: Bool { !workspaceUndoStack.isEmpty }
    public var canRedoWorkspace: Bool { !workspaceRedoStack.isEmpty }
    public var workspaceTotalDuration: Double { workspaceTimeline.totalDurationSeconds }

    public func workspaceMediaItem(for clip: WorkspaceTimelineClip) -> MediaBinItem? {
        mediaItems.first(where: { $0.id == clip.mediaItemID })
    }

    public func isWorkspaceClipPhoto(_ clip: WorkspaceTimelineClip) -> Bool {
        workspaceMediaItem(for: clip)?.assetType == .photo
    }

    public func isWorkspaceItemEdited(_ item: MediaBinItem) -> Bool {
        switch item.assetType {
        case .photo:
            return (photoGradesByClipID[item.id] ?? .default).isEdited
        case .video:
            return effectiveVideoGrade(for: item.id).isEdited
        }
    }

    public func workspaceSourceDuration(for mediaItemID: UUID) -> Double {
        guard let item = mediaItems.first(where: { $0.id == mediaItemID }) else { return 10.0 }
        if item.assetType == .photo {
            return 30.0
        }
        if let dur = item.metadata?.durationSeconds, dur > 0.1 {
            return dur
        }
        return 10.0
    }

    public func prepareWorkspaceOnEnter() {
        let validIDs = Set(mediaItems.map(\.id))
        workspaceTimeline.clips.removeAll { !validIDs.contains($0.mediaItemID) }
        if selectedWorkspaceClipID == nil || !workspaceTimeline.clips.contains(where: { $0.id == selectedWorkspaceClipID }) {
            selectedWorkspaceClipID = workspaceTimeline.clips.first?.id
        }
        workspacePlayheadSeconds = min(max(0, workspacePlayheadSeconds), workspaceTotalDuration)
        workspaceGradedPhotoCache.removeAll()
        workspaceActivePhotoMediaID = nil

        renderer?.updatePointColorVisualization(enabled: false, selectedIndex: -1)
        renderer?.updateVideoMaskOverlay(enabled: false, selectedMaskID: nil)
        renderer?.updateBypassGrading(false)

        generateWorkspaceFilmstripsIfNeeded()
        if workspaceTimeline.clips.isEmpty {
            workspaceActivePhotoImage = nil
            renderer?.clearFrameAndFlushCache()
        } else {
            prewarmWorkspacePlaybackCaches()
            renderWorkspaceFrameAtPlayhead(accurate: true)
        }
    }

    private func pushWorkspaceUndoSnapshot() {
        workspaceUndoStack.append(workspaceTimeline)
        if workspaceUndoStack.count > 30 {
            workspaceUndoStack.removeFirst(workspaceUndoStack.count - 30)
        }
        workspaceRedoStack.removeAll()
    }

    public func undoWorkspaceEdit() {
        guard let previous = workspaceUndoStack.popLast() else { return }
        pauseWorkspacePlayback()
        workspaceRedoStack.append(workspaceTimeline)
        workspaceTimeline = previous
        if let sel = selectedWorkspaceClipID, !workspaceTimeline.clips.contains(where: { $0.id == sel }) {
            selectedWorkspaceClipID = workspaceTimeline.clips.first?.id
        }
        if let audioSel = selectedWorkspaceAudioClipID, !workspaceTimeline.audioClips.contains(where: { $0.id == audioSel }) {
            selectedWorkspaceAudioClipID = nil
        }
        workspacePlayheadSeconds = min(max(0, workspacePlayheadSeconds), workspaceTotalDuration)
        schedulePersistActiveProject()
        generateWorkspaceFilmstripsIfNeeded()
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func redoWorkspaceEdit() {
        guard let next = workspaceRedoStack.popLast() else { return }
        pauseWorkspacePlayback()
        workspaceUndoStack.append(workspaceTimeline)
        workspaceTimeline = next
        if let sel = selectedWorkspaceClipID, !workspaceTimeline.clips.contains(where: { $0.id == sel }) {
            selectedWorkspaceClipID = workspaceTimeline.clips.first?.id
        }
        if let audioSel = selectedWorkspaceAudioClipID, !workspaceTimeline.audioClips.contains(where: { $0.id == audioSel }) {
            selectedWorkspaceAudioClipID = nil
        }
        workspacePlayheadSeconds = min(max(0, workspacePlayheadSeconds), workspaceTotalDuration)
        schedulePersistActiveProject()
        generateWorkspaceFilmstripsIfNeeded()
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func selectWorkspaceClip(_ id: UUID?) {
        selectedWorkspaceClipID = id
        if id != nil {
            selectedWorkspaceAudioClipID = nil
            selectedWorkspaceTextID = nil
        }
    }

    public var selectedWorkspaceAudioClip: WorkspaceAudioClip? {
        guard let id = selectedWorkspaceAudioClipID else { return nil }
        return workspaceTimeline.audioClips.first(where: { $0.id == id })
    }

    public func selectWorkspaceAudioClip(_ id: UUID?) {
        selectedWorkspaceAudioClipID = id
        if id != nil {
            selectedWorkspaceClipID = nil
            selectedWorkspaceTextID = nil
            activeTransitionEditClipID = nil
        }
    }

    public var selectedWorkspaceTextItem: WorkspaceTextOverlayItem? {
        guard let id = selectedWorkspaceTextID else { return nil }
        return workspaceTimeline.textOverlays.first(where: { $0.id == id })
    }

    public var activeWorkspaceTextOverlays: [WorkspaceTextOverlayItem] {
        workspaceTimeline.activeTextOverlays(at: workspacePlayheadSeconds)
    }

    public func selectWorkspaceTextOverlay(_ id: UUID?) {
        selectedWorkspaceTextID = id
        if id != nil {
            selectedWorkspaceClipID = nil
            selectedWorkspaceAudioClipID = nil
            activeTransitionEditClipID = nil
        }
    }

    public func addWorkspaceTextOverlay(
        text: String,
        startSeconds: Double? = nil,
        durationSeconds: Double = 3.0,
        fontSize: Double = 44,
        colorHex: String = "#FFFFFF",
        normalizedY: Double = 0.84,
        hasBackground: Bool = true
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pushWorkspaceUndoSnapshot()
        let total = max(0.5, workspaceTotalDuration)
        let start = min(max(0, startSeconds ?? workspacePlayheadSeconds), max(0, total - 0.2))
        let clampedDur = min(max(0.2, durationSeconds), max(0.2, total - start))
        let item = WorkspaceTextOverlayItem(
            text: trimmed,
            startSeconds: start,
            durationSeconds: clampedDur,
            fontSize: fontSize,
            colorHex: colorHex,
            normalizedY: normalizedY,
            hasBackground: hasBackground
        )
        workspaceTimeline.textOverlays.append(item)
        selectWorkspaceTextOverlay(item.id)
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("已添加文字字幕")
    }

    public func updateWorkspaceTextOverlay(id: UUID, update: (inout WorkspaceTextOverlayItem) -> Void) {
        guard let idx = workspaceTimeline.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        pushWorkspaceUndoSnapshot()
        update(&workspaceTimeline.textOverlays[idx])
        let total = max(0.5, workspaceTotalDuration)
        workspaceTimeline.textOverlays[idx].startSeconds = min(max(0, workspaceTimeline.textOverlays[idx].startSeconds), max(0, total - 0.2))
        workspaceTimeline.textOverlays[idx].durationSeconds = max(0.2, min(workspaceTimeline.textOverlays[idx].durationSeconds, max(0.2, total - workspaceTimeline.textOverlays[idx].startSeconds)))
        schedulePersistActiveProject()
    }

    public func deleteWorkspaceTextOverlay(id: UUID) {
        guard let idx = workspaceTimeline.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        pushWorkspaceUndoSnapshot()
        workspaceTimeline.textOverlays.remove(at: idx)
        if selectedWorkspaceTextID == id {
            selectedWorkspaceTextID = nil
        }
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("已删除文字字幕")
    }

    public func appendMediaItemsToWorkspace(_ ids: [UUID], showConfirmationToast: Bool = false) {
        let itemsToAdd = ids.compactMap { id in
            mediaItems.first(where: { $0.id == id && ($0.assetType == .photo || $0.containerKind != .canonCRM) })
        }
        guard !itemsToAdd.isEmpty else { return }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()

        Task { [weak self] in
            guard let self else { return }
            var newClips: [WorkspaceTimelineClip] = []
            for item in itemsToAdd {
                if item.assetType == .photo {
                    let clip = WorkspaceTimelineClip(
                        mediaItemID: item.id,
                        sourceStartSeconds: 0,
                        sourceEndSeconds: 3.0,
                        speed: 1.0,
                        volume: 0.0
                    )
                    newClips.append(clip)
                } else {
                    var duration = item.metadata?.durationSeconds ?? 0
                    if duration <= 0.1 {
                        if let asset = await self.resolveAVAssetForWorkspace(item: item) {
                            let loaded = try? await asset.load(.duration)
                            if let loaded, loaded.isNumeric, loaded.seconds > 0.1 {
                                duration = loaded.seconds
                            }
                        }
                    }
                    if duration <= 0.1 { duration = 3.0 }
                    let clipGrade = self.effectiveVideoGrade(for: item.id)
                    let bounds = clipGrade.trimRange.resolved(forDuration: duration, minimumDuration: 0.2)
                    let clip = WorkspaceTimelineClip(
                        mediaItemID: item.id,
                        sourceStartSeconds: bounds.start,
                        sourceEndSeconds: bounds.end
                    )
                    newClips.append(clip)
                }
            }
            guard !newClips.isEmpty else { return }
            let insertTime = self.workspaceTotalDuration
            self.workspaceTimeline.clips.append(contentsOf: newClips)
            self.selectedWorkspaceClipID = newClips.first?.id
            if self.workspaceTimeline.clips.count == newClips.count {
                self.workspacePlayheadSeconds = 0
            } else {
                self.workspacePlayheadSeconds = insertTime
            }
            self.schedulePersistActiveProject()
            self.generateWorkspaceFilmstripsIfNeeded()
            self.renderWorkspaceFrameAtPlayhead(accurate: true)
            if showConfirmationToast {
                self.showToast("已将 \(newClips.count) 个素材加入时间轴")
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    public func replaceSelectedWorkspaceClip(with mediaItemID: UUID) {
        guard let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }),
              let item = mediaItems.first(where: { $0.id == mediaItemID && ($0.assetType == .photo || $0.containerKind != .canonCRM) }) else {
            return
        }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()

        Task { [weak self] in
            guard let self else { return }
            let startSec: Double
            let endSec: Double
            if item.assetType == .photo {
                startSec = 0
                endSec = 3.0
            } else {
                var duration = item.metadata?.durationSeconds ?? 0
                if duration <= 0.1, let asset = await self.resolveAVAssetForWorkspace(item: item) {
                    let loaded = try? await asset.load(.duration)
                    if let loaded, loaded.isNumeric, loaded.seconds > 0.1 {
                        duration = loaded.seconds
                    }
                }
                if duration <= 0.1 { duration = 3.0 }
                let clipGrade = self.effectiveVideoGrade(for: item.id)
                let bounds = clipGrade.trimRange.resolved(forDuration: duration, minimumDuration: 0.2)
                startSec = bounds.start
                endSec = bounds.end
            }
            guard index < self.workspaceTimeline.clips.count else { return }
            var updated = self.workspaceTimeline.clips[index]
            updated.mediaItemID = item.id
            updated.sourceStartSeconds = startSec
            updated.sourceEndSeconds = endSec
            if item.assetType == .photo {
                updated.speed = 1.0
                updated.volume = 0.0
            }
            self.workspaceTimeline.clips[index] = updated
            self.workspacePlayheadSeconds = min(self.workspacePlayheadSeconds, self.workspaceTotalDuration)
            self.schedulePersistActiveProject()
            self.generateWorkspaceFilmstripsIfNeeded()
            self.renderWorkspaceFrameAtPlayhead(accurate: true)
            self.showToast("已替换为 \(item.filename)")
        }
    }

    public func updateSelectedWorkspaceClipDuration(_ seconds: Double, commitUndo: Bool = true) {
        guard let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        let clamped = min(max(0.3, seconds), 30.0)
        if commitUndo {
            pushWorkspaceUndoSnapshot()
        }
        var clip = workspaceTimeline.clips[index]
        clip.sourceStartSeconds = 0
        clip.sourceEndSeconds = clamped
        clip.speed = 1.0
        workspaceTimeline.clips[index] = clip
        workspacePlayheadSeconds = min(max(0, workspacePlayheadSeconds), workspaceTotalDuration)
        schedulePersistActiveProject()
    }

    public func splitSelectedWorkspaceClipAtPlayhead() {
        guard let hit = workspaceTimeline.hitTest(timelineSeconds: workspacePlayheadSeconds) else {
            showToast("请将播放头移至片段中间")
            return
        }
        let clip = hit.clip
        let minSegment = 0.2
        let splitSource = hit.sourceTimeSeconds
        guard splitSource - clip.sourceStartSeconds >= minSegment,
              clip.sourceEndSeconds - splitSource >= minSegment else {
            showToast("片段过短，无法在此处分割")
            return
        }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()

        var left = clip
        left.sourceEndSeconds = splitSource
        left.setTransition(nil)

        let right = WorkspaceTimelineClip(
            mediaItemID: clip.mediaItemID,
            sourceStartSeconds: splitSource,
            sourceEndSeconds: clip.sourceEndSeconds,
            speed: clip.speed,
            volume: clip.volume,
            transitionToNext: clip.transitionToNext,
            transitionDurationSeconds: clip.transitionDurationSeconds,
            outgoingTransition: clip.outgoingTransition
        )
        workspaceTimeline.clips[hit.index] = left
        workspaceTimeline.clips.insert(right, at: hit.index + 1)
        selectedWorkspaceClipID = right.id
        schedulePersistActiveProject()
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public func duplicateSelectedWorkspaceClip() {
        guard let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()
        let original = workspaceTimeline.clips[index]
        let copy = WorkspaceTimelineClip(
            mediaItemID: original.mediaItemID,
            sourceStartSeconds: original.sourceStartSeconds,
            sourceEndSeconds: original.sourceEndSeconds,
            speed: original.speed,
            volume: original.volume,
            transitionToNext: .none,
            transitionDurationSeconds: original.transitionDurationSeconds
        )
        workspaceTimeline.clips.insert(copy, at: index + 1)
        selectedWorkspaceClipID = copy.id
        schedulePersistActiveProject()
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func deleteSelectedWorkspaceClip() {
        guard let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()
        workspaceTimeline.clips.remove(at: index)
        if workspaceTimeline.clips.isEmpty {
            selectedWorkspaceClipID = nil
            workspacePlayheadSeconds = 0
            renderer?.clearFrameAndFlushCache()
        } else {
            let nextIndex = min(index, workspaceTimeline.clips.count - 1)
            selectedWorkspaceClipID = workspaceTimeline.clips[nextIndex].id
            workspacePlayheadSeconds = min(workspacePlayheadSeconds, workspaceTotalDuration)
            renderWorkspaceFrameAtPlayhead(accurate: true)
        }
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public func moveSelectedWorkspaceClip(offset: Int) {
        guard offset != 0,
              let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        let target = index + offset
        guard target >= 0 && target < workspaceTimeline.clips.count else { return }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()
        let clip = workspaceTimeline.clips.remove(at: index)
        workspaceTimeline.clips.insert(clip, at: target)
        if let start = workspaceTimeline.startTime(for: clip.id) {
            workspacePlayheadSeconds = start
        }
        schedulePersistActiveProject()
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func trimWorkspaceClip(id: UUID, sourceStart: Double?, sourceEnd: Double?, commitUndo: Bool) {
        guard let index = workspaceTimeline.clips.firstIndex(where: { $0.id == id }) else { return }
        if commitUndo {
            pushWorkspaceUndoSnapshot()
        }
        let maxDuration = max(workspaceTimeline.clips[index].sourceEndSeconds, workspaceSourceDuration(for: workspaceTimeline.clips[index].mediaItemID))
        var clip = workspaceTimeline.clips[index]
        if let newStart = sourceStart {
            clip.sourceStartSeconds = min(max(0, newStart), clip.sourceEndSeconds - 0.2)
        }
        if let newEnd = sourceEnd {
            clip.sourceEndSeconds = max(clip.sourceStartSeconds + 0.2, min(maxDuration, newEnd))
        }
        workspaceTimeline.clips[index] = clip
        workspacePlayheadSeconds = min(max(0, workspacePlayheadSeconds), workspaceTotalDuration)
        schedulePersistActiveProject()
        renderWorkspaceFrameAtPlayhead(accurate: false)
    }

    public func updateSelectedWorkspaceClipSpeed(_ speed: Double) {
        guard let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()
        workspaceTimeline.clips[index].speed = min(max(speed, 0.25), 4.0)
        workspacePlayheadSeconds = min(workspacePlayheadSeconds, workspaceTotalDuration)
        schedulePersistActiveProject()
        renderWorkspaceFrameAtPlayhead(accurate: true)
    }

    public func updateSelectedWorkspaceClipVolume(_ volume: Double) {
        guard let selectedID = selectedWorkspaceClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == selectedID }) else {
            return
        }
        workspaceTimeline.clips[index].volume = min(max(volume, 0.0), 1.0)
        schedulePersistActiveProject()
    }

    public var activeTransitionEditClip: WorkspaceTimelineClip? {
        guard let id = activeTransitionEditClipID else { return nil }
        return workspaceTimeline.clips.first(where: { $0.id == id })
    }

    public func updateWorkspaceClipTransition(id: UUID, style: WorkspaceTransitionStyle) {
        guard let index = workspaceTimeline.clips.firstIndex(where: { $0.id == id }) else { return }
        pushWorkspaceUndoSnapshot()
        switch style {
        case .none:
            workspaceTimeline.clips[index].setTransition(nil)
        case .crossDissolve:
            let entry = WorkspaceTransitionCatalog.entry(for: "cross_dissolve")
            workspaceTimeline.clips[index].setTransition(entry?.makeTransitionConfig() ?? WorkspaceTransitionConfig(effectID: "cross_dissolve", name: "叠化"))
        case .dipToBlack:
            let entry = WorkspaceTransitionCatalog.entry(for: "dip_to_black")
            workspaceTimeline.clips[index].setTransition(entry?.makeTransitionConfig() ?? WorkspaceTransitionConfig(effectID: "dip_to_black", name: "黑场", durationSeconds: 0.60))
        }
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func openWorkspaceTransitionEditor(for clipID: UUID) {
        guard let index = workspaceTimeline.clips.firstIndex(where: { $0.id == clipID }),
              index < workspaceTimeline.clips.count - 1 else { return }
        pauseWorkspacePlayback()
        stopWorkspaceTransitionOneShotPreview()
        transitionEditSnapshotTimeline = workspaceTimeline
        activeTransitionEditClipID = clipID
        if let boundary = workspaceTimeline.endTime(for: clipID) {
            seekWorkspace(to: max(0, boundary - 0.02), accurate: true)
        }
        if workspaceTimeline.clips[index].resolvedTransition != nil {
            playActiveTransitionOneShotPreview()
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func previewWorkspaceTransition(_ entry: WorkspaceTransitionCatalogEntry?) {
        guard let clipID = activeTransitionEditClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == clipID }) else { return }
        if let entry {
            let existingDuration = workspaceTimeline.clips[index].resolvedTransition?.durationSeconds
            var config = entry.makeTransitionConfig()
            if let existingDuration {
                config.durationSeconds = existingDuration
            }
            workspaceTimeline.clips[index].setTransition(config)
            playActiveTransitionOneShotPreview()
        } else {
            workspaceTimeline.clips[index].setTransition(nil)
            stopWorkspaceTransitionOneShotPreview()
            renderWorkspaceFrameAtPlayhead(accurate: true)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    public func updateActiveWorkspaceTransitionDuration(_ duration: Double) {
        guard let clipID = activeTransitionEditClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == clipID }),
              var current = workspaceTimeline.clips[index].resolvedTransition else { return }
        let clamped = min(max(WorkspaceTransitionConfig.minDurationSeconds, duration), WorkspaceTransitionConfig.maxDurationSeconds)
        current.durationSeconds = clamped
        workspaceTimeline.clips[index].setTransition(current)
        playActiveTransitionOneShotPreview()
    }

    public func applyActiveWorkspaceTransitionToAll() {
        guard let clipID = activeTransitionEditClipID,
              let sourceClip = workspaceTimeline.clips.first(where: { $0.id == clipID }) else { return }
        let targetConfig = sourceClip.resolvedTransition
        let cutCount = max(0, workspaceTimeline.clips.count - 1)
        guard cutCount > 0 else { return }
        for idx in 0..<cutCount {
            workspaceTimeline.clips[idx].setTransition(targetConfig)
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast(targetConfig == nil ? "已清除全部切点转场" : "已将「\(targetConfig?.name ?? "转场")」应用到全部 \(cutCount) 处切点")
    }

    public func commitWorkspaceTransitionEdit() {
        stopWorkspaceTransitionOneShotPreview()
        if let snapshot = transitionEditSnapshotTimeline, snapshot != workspaceTimeline {
            workspaceUndoStack.append(snapshot)
            if workspaceUndoStack.count > 30 {
                workspaceUndoStack.removeFirst(workspaceUndoStack.count - 30)
            }
            workspaceRedoStack.removeAll()
            schedulePersistActiveProject()
        }
        transitionEditSnapshotTimeline = nil
        activeTransitionEditClipID = nil
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    public func cancelWorkspaceTransitionEdit() {
        stopWorkspaceTransitionOneShotPreview()
        if let snapshot = transitionEditSnapshotTimeline {
            workspaceTimeline = snapshot
        }
        transitionEditSnapshotTimeline = nil
        activeTransitionEditClipID = nil
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func stopWorkspaceTransitionOneShotPreview() {
        workspaceTransitionPreviewTask?.cancel()
        workspaceTransitionPreviewTask = nil
        workspaceTransitionPreviewImage = nil
    }

    /// Plays a smooth 60fps one-shot preview of the currently selected transition across the cut seam.
    private func playActiveTransitionOneShotPreview() {
        guard let clipID = activeTransitionEditClipID,
              let index = workspaceTimeline.clips.firstIndex(where: { $0.id == clipID }),
              index + 1 < workspaceTimeline.clips.count,
              let config = workspaceTimeline.clips[index].resolvedTransition else {
            stopWorkspaceTransitionOneShotPreview()
            return
        }
        let fromClip = workspaceTimeline.clips[index]
        let toClip = workspaceTimeline.clips[index + 1]
        let previewDuration = max(0.25, config.durationSeconds)

        workspaceTransitionPreviewTask?.cancel()
        workspaceTransitionPreviewTask = Task { [weak self] in
            guard let self else { return }
            let fromTime = max(fromClip.sourceStartSeconds, fromClip.sourceEndSeconds - 0.04)
            let toTime = toClip.sourceStartSeconds
            guard let fromCG = await self.resolveWorkspaceBoundaryCGImage(for: fromClip, atSourceTime: fromTime),
                  let toCG = await self.resolveWorkspaceBoundaryCGImage(for: toClip, atSourceTime: toTime),
                  !Task.isCancelled else { return }

            let fromBox = SendableCGImageBox(image: fromCG)
            let toBox = SendableCGImageBox(image: toCG)
            let startClock = CACurrentMediaTime()
            let frameIntervalNS: UInt64 = 16_000_000

            while !Task.isCancelled {
                let elapsed = CACurrentMediaTime() - startClock
                let progress = min(max(elapsed / previewDuration, 0.0), 1.0)
                let rendered = await Task.detached(priority: .userInitiated) {
                    guard let a = fromBox.image, let b = toBox.image else {
                        return SendableCGImageBox(image: nil)
                    }
                    let out = WorkspaceTransitionCompositor.shared.render(
                        from: a,
                        to: b,
                        transition: config,
                        rawProgress: progress
                    )
                    return SendableCGImageBox(image: out)
                }.value
                guard !Task.isCancelled else { return }
                if let cg = rendered.image {
                    self.workspaceTransitionPreviewImage = UIImage(cgImage: cg)
                }
                if progress >= 1.0 {
                    break
                }
                try? await Task.sleep(nanoseconds: frameIntervalNS)
            }
        }
    }

    private func resolveWorkspaceBoundaryCGImage(for clip: WorkspaceTimelineClip, atSourceTime sourceSeconds: Double) async -> CGImage? {
        guard let item = mediaItems.first(where: { $0.id == clip.mediaItemID }) else { return nil }
        let cacheKey = "\(item.id.uuidString)-\(Int((sourceSeconds * 10.0).rounded()))"
        if let cached = workspaceBoundaryCGImageCache[cacheKey] {
            return cached
        }

        if item.assetType == .photo {
            if let graded = workspaceGradedPhotoCache[item.id]?.cgImage {
                workspaceBoundaryCGImageCache[cacheKey] = graded
                return graded
            }
            if let img = await resolveWorkspacePhotoImage(for: item, maxPixelSize: 1280), let cg = img.cgImage {
                workspaceBoundaryCGImageCache[cacheKey] = cg
                return cg
            }
            return thumbnails[item.id]?.cgImage
        }

        guard let asset = await resolveAVAssetForWorkspace(item: item) else {
            return thumbnails[item.id]?.cgImage
        }
        let assetBox = SendableAVAssetBox(asset: asset)
        let clamped = max(0, sourceSeconds)
        let extracted = await Task.detached(priority: .userInitiated) {
            guard let target = assetBox.asset else { return SendableCGImageBox(image: nil) }
            let generator = AVAssetImageGenerator(asset: target)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
            let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
            let cg = try? await generator.image(at: cmTime).image
            return SendableCGImageBox(image: cg)
        }.value

        if let cg = extracted.image {
            if workspaceBoundaryCGImageCache.count > 24 {
                workspaceBoundaryCGImageCache.removeAll()
            }
            workspaceBoundaryCGImageCache[cacheKey] = cg
            return cg
        }
        return thumbnails[item.id]?.cgImage
    }

    public func openSelectedWorkspaceClipInDevelop() {
        let targetClip = selectedWorkspaceClip ?? workspaceTimeline.hitTest(timelineSeconds: workspacePlayheadSeconds)?.clip
        guard let clip = targetClip,
              let item = mediaItems.first(where: { $0.id == clip.mediaItemID }) else {
            return
        }
        pauseWorkspacePlayback()
        Task { [weak self] in
            guard let self else { return }
            await self.selectAndDevelop(item: item)
        }
    }

    /// Switches Video Develop to a specific clip from the Develop zoomable multi-clip timeline,
    /// keeping the bottom grading deck (LUT / Basic / Curve / Mixer / Trim / Rating) synchronized.
    public func switchDevelopToWorkspaceClip(
        _ clip: WorkspaceTimelineClip,
        targetSourceTime: Double? = nil
    ) {
        guard let item = mediaItems.first(where: { $0.id == clip.mediaItemID }) else { return }
        selectedWorkspaceClipID = clip.id
        if selectedClipID == item.id {
            if let targetSourceTime {
                let clamped = min(max(0, targetSourceTime), max(0, durationSeconds))
                endScrubbing(at: clamped)
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            await self.selectAndDevelop(item: item)
            if let targetSourceTime, self.selectedClipID == item.id {
                let clamped = min(max(0, targetSourceTime), max(0, self.durationSeconds))
                self.endScrubbing(at: clamped)
            }
        }
    }

    public func ensureDevelopTimelineFilmstripsLoaded() {
        generateWorkspaceFilmstripsIfNeeded()
        ensureVideoTrimFilmstripLoaded()
    }

    public func seekWorkspace(to seconds: Double, accurate: Bool) {
        let clamped = min(max(0, seconds), workspaceTotalDuration)
        workspacePlayheadSeconds = clamped
        if let hit = workspaceTimeline.hitTest(timelineSeconds: clamped) {
            if selectedWorkspaceClipID == nil && selectedWorkspaceAudioClipID == nil {
                selectedWorkspaceClipID = hit.clip.id
            }
        }
        if isWorkspacePlaying {
            workspaceAudioPlayback.sync(timeline: workspaceTimeline, playheadSeconds: clamped, isPlaying: true)
        }
        renderWorkspaceFrameAtPlayhead(accurate: accurate)
    }

    public func toggleWorkspacePlayback() {
        if isWorkspacePlaying {
            pauseWorkspacePlayback()
        } else {
            startWorkspacePlayback()
        }
    }

    public func pauseWorkspacePlayback() {
        isWorkspacePlaying = false
        workspacePlaybackTask?.cancel()
        workspacePlaybackTask = nil
        workspaceDecoder?.pause()
        workspaceAudioPlayback.pauseTimelineAudio()
    }

    /// Pre-warms timeline photo renders and transition boundary CGImages in the background
    /// so playback crosses beat cuts and transitions without disk-decode hitches.
    private func prewarmWorkspacePlaybackCaches() {
        let clipsSnapshot = workspaceTimeline.clips
        guard !clipsSnapshot.isEmpty else { return }
        workspacePrewarmTask?.cancel()
        workspacePrewarmTask = Task { [weak self] in
            guard let self else { return }
            // 1. Pre-warm graded photo previews at crisp 1280px
            for clip in clipsSnapshot {
                if Task.isCancelled { return }
                guard let item = self.mediaItems.first(where: { $0.id == clip.mediaItemID }),
                      item.assetType == .photo,
                      self.workspaceGradedPhotoCache[item.id] == nil else { continue }
                if let img = await self.resolveWorkspacePhotoImage(for: item, maxPixelSize: 1280) {
                    self.workspaceGradedPhotoCache[item.id] = img
                }
            }
            // 2. Pre-warm transition boundary CGImages
            guard clipsSnapshot.count >= 2 else { return }
            for i in 0..<(clipsSnapshot.count - 1) {
                if Task.isCancelled { return }
                let fromClip = clipsSnapshot[i]
                guard fromClip.resolvedTransition != nil else { continue }
                let toClip = clipsSnapshot[i + 1]
                let fromTime = max(fromClip.sourceStartSeconds, fromClip.sourceEndSeconds - 0.04)
                _ = await self.resolveWorkspaceBoundaryCGImage(for: fromClip, atSourceTime: fromTime)
                _ = await self.resolveWorkspaceBoundaryCGImage(for: toClip, atSourceTime: toClip.sourceStartSeconds)
            }
        }
    }

    private func startWorkspacePlayback() {
        guard !workspaceTimeline.clips.isEmpty, workspaceTotalDuration > 0.05 else { return }
        if workspacePlayheadSeconds >= workspaceTotalDuration - 0.04 {
            workspacePlayheadSeconds = 0
        }
        isWorkspacePlaying = true
        prewarmWorkspacePlaybackCaches()
        workspaceAudioPlayback.sync(timeline: workspaceTimeline, playheadSeconds: workspacePlayheadSeconds, isPlaying: true)
        workspacePlaybackTask?.cancel()
        workspacePlaybackTask = Task { [weak self] in
            guard let self else { return }
            let anchorTimeline = self.workspacePlayheadSeconds
            let anchorWall = CACurrentMediaTime()
            let targetFrameInterval: CFTimeInterval = 1.0 / 30.0

            while !Task.isCancelled && self.isWorkspacePlaying {
                let frameStart = CACurrentMediaTime()
                let nextTime = anchorTimeline + (frameStart - anchorWall)
                if nextTime >= self.workspaceTotalDuration {
                    self.workspacePlayheadSeconds = self.workspaceTotalDuration
                    await self.renderWorkspaceFrameNow(at: self.workspacePlayheadSeconds, accurate: true)
                    self.pauseWorkspacePlayback()
                    break
                } else {
                    self.workspacePlayheadSeconds = nextTime
                    self.workspaceAudioPlayback.sync(timeline: self.workspaceTimeline, playheadSeconds: nextTime, isPlaying: true)
                    await self.renderWorkspaceFrameNow(at: nextTime, accurate: false)
                }
                let elapsed = CACurrentMediaTime() - frameStart
                let remaining = max(0.004, targetFrameInterval - elapsed)
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
        }
    }

    private func renderWorkspaceFrameAtPlayhead(accurate: Bool) {
        workspacePendingScrubTarget = (workspacePlayheadSeconds, accurate)
        guard !isWorkspaceRenderLoopRunning else { return }
        isWorkspaceRenderLoopRunning = true
        workspaceRenderTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkspaceRenderLoopRunning = false }
            while !Task.isCancelled, let next = self.workspacePendingScrubTarget {
                self.workspacePendingScrubTarget = nil
                await self.renderWorkspaceFrameNow(at: next.seconds, accurate: next.accurate)
            }
        }
    }

    private func renderWorkspaceFrameNow(at timelineSeconds: Double, accurate: Bool) async {
        if let activeTrans = workspaceTimeline.activeTransition(at: timelineSeconds) {
            workspaceDecoder?.pause()
            let fromTime = max(activeTrans.fromClip.sourceStartSeconds, activeTrans.fromClip.sourceEndSeconds - 0.04)
            let toTime = activeTrans.toClip.sourceStartSeconds
            if let fromCG = await resolveWorkspaceBoundaryCGImage(for: activeTrans.fromClip, atSourceTime: fromTime),
               let toCG = await resolveWorkspaceBoundaryCGImage(for: activeTrans.toClip, atSourceTime: toTime),
               !Task.isCancelled {
                let fromBox = SendableCGImageBox(image: fromCG)
                let toBox = SendableCGImageBox(image: toCG)
                let trans = activeTrans.transition
                let progress = activeTrans.rawProgress
                // Cap live playback transition compositing at 640px long edge (~75% faster GPU bloom/blur)
                let maxEdge: CGFloat = isWorkspacePlaying ? 640.0 : 1080.0
                let w = CGFloat(fromCG.width)
                let h = CGFloat(fromCG.height)
                let scale = min(1.0, maxEdge / max(w, h, 1))
                let previewSize = CGSize(width: max(2, (w * scale).rounded()), height: max(2, (h * scale).rounded()))

                let rendered = await Task.detached(priority: .userInitiated) {
                    guard let a = fromBox.image, let b = toBox.image else {
                        return SendableCGImageBox(image: nil)
                    }
                    let out = WorkspaceTransitionCompositor.shared.render(
                        from: a,
                        to: b,
                        transition: trans,
                        rawProgress: progress,
                        outputSize: previewSize
                    )
                    return SendableCGImageBox(image: out)
                }.value
                if !Task.isCancelled, let outCG = rendered.image {
                    workspaceTransitionPreviewImage = UIImage(cgImage: outCG)
                    return
                }
            }
        }

        if workspaceTransitionPreviewImage != nil {
            workspaceTransitionPreviewImage = nil
        }

        guard let hit = workspaceTimeline.hitTest(timelineSeconds: timelineSeconds) else {
            workspaceDecoder?.pause()
            if workspaceActivePhotoImage != nil {
                workspaceActivePhotoImage = nil
                workspaceActivePhotoMediaID = nil
            }
            renderer?.clearFrameAndFlushCache()
            return
        }
        guard let item = mediaItems.first(where: { $0.id == hit.clip.mediaItemID }) else { return }

        if item.assetType == .photo {
            workspaceDecoder?.pause()
            // Skip redundant @Observable writes when the same photo is already displayed
            if workspaceActivePhotoMediaID == item.id && workspaceActivePhotoImage != nil {
                return
            }
            if let cached = workspaceGradedPhotoCache[item.id] {
                workspaceActivePhotoMediaID = item.id
                workspaceActivePhotoImage = cached
                return
            }
            if let img = await resolveWorkspacePhotoImage(for: item, maxPixelSize: 1280) {
                workspaceGradedPhotoCache[item.id] = img
                workspaceActivePhotoMediaID = item.id
                workspaceActivePhotoImage = img
            } else {
                workspaceActivePhotoMediaID = item.id
                workspaceActivePhotoImage = thumbnails[item.id]
            }
            return
        }

        if workspaceActivePhotoImage != nil {
            workspaceActivePhotoImage = nil
            workspaceActivePhotoMediaID = nil
        }
        guard let decoder = await ensureWorkspaceDecoder(for: item) else { return }
        guard !Task.isCancelled else { return }

        let clipGrade = effectiveVideoGrade(for: item.id)
        renderer?.updateOrientation(decoder.orientation)
        renderer?.updateGrade(clipGrade)
        renderer?.updateBypassGrading(false)

        let clampedSource = min(max(0, hit.sourceTimeSeconds), max(0, decoder.durationSeconds - 0.02))

        if isWorkspacePlaying && abs(hit.clip.speed - 1.0) < 0.05 {
            // Continuous hardware playback: only seek on clip entry or large drift instead of 30x/sec seek flushes
            let drift = abs(decoder.currentTimeSeconds - clampedSource)
            if !decoder.isPlaying || drift > 0.28 {
                await decoder.seek(to: clampedSource, accurate: false)
                if isWorkspacePlaying {
                    decoder.play()
                }
            }
            if let frame = decoder.pullFrameForDisplay(hostTime: CACurrentMediaTime()) ?? decoder.pullFrameAtCurrentTime() {
                renderer?.submitPixelBuffer(frame.pixelBuffer, presentationTime: frame.presentationTime)
                renderer?.forceRedraw()
            }
        } else {
            decoder.pause()
            await decoder.seek(to: clampedSource, accurate: accurate)
            if let frame = decoder.pullFrameAtCurrentTime() {
                renderer?.submitPixelBuffer(frame.pixelBuffer, presentationTime: frame.presentationTime)
                renderer?.forceRedraw()
            } else if !isWorkspacePlaying, let asset = await resolveAVAssetForWorkspace(item: item) {
                let fallbackTime = CMTime(seconds: clampedSource, preferredTimescale: 600)
                if let fallback = await generateFallbackPixelBuffer(asset: asset, at: fallbackTime) {
                    renderer?.submitPixelBuffer(fallback, presentationTime: fallbackTime)
                    renderer?.forceRedraw()
                }
            }
        }
    }

    private func resolveWorkspacePhotoImage(for item: MediaBinItem, maxPixelSize: Int) async -> UIImage? {
        let engine = photoEngine
        let pGrade = photoGradesByClipID[item.id] ?? .default
        var baseCG: CGImage? = nil

        if let localID = item.photoLocalIdentifier {
            if let previewUI = await fetchPhotoPreviewImage(localIdentifier: localID, maxPixelSize: CGFloat(maxPixelSize)) {
                baseCG = previewUI.cgImage
            }
        } else if FileManager.default.fileExists(atPath: item.url.path) {
            let url = item.url
            let box = await Task.detached(priority: .userInitiated) {
                SendableCGImageBox(image: engine.generateThumbnail(from: url, maxPixelSize: maxPixelSize))
            }.value
            baseCG = box.image
        }

        guard let rawCG = baseCG else {
            return thumbnails[item.id]
        }
        guard pGrade.isEdited else {
            return UIImage(cgImage: rawCG)
        }
        let gradedBox = await Task.detached(priority: .userInitiated) {
            let ci = CIImage(cgImage: rawCG)
            return SendableCGImageBox(image: engine.renderPresetThumbnailCGImage(baseCI: ci, grade: pGrade))
        }.value
        return UIImage(cgImage: gradedBox.image ?? rawCG)
    }

    private func ensureWorkspaceDecoder(for item: MediaBinItem) async -> (any VideoFrameDecoder)? {
        if workspaceDecoderMediaID == item.id, let existing = workspaceDecoder, existing.canPlayFrames {
            return existing
        }
        workspaceDecoder?.close()
        workspaceDecoder = nil
        workspaceDecoderMediaID = nil

        guard let asset = await resolveAVAssetForWorkspace(item: item) else { return nil }
        do {
            let opened = try await AVFoundationFrameDecoder.open(
                asset: asset,
                filename: item.filename,
                fileSizeBytes: item.fileSizeBytes,
                sourceURL: item.photoLocalIdentifier == nil ? item.url : nil
            )
            workspaceDecoder = opened.decoder
            workspaceDecoderMediaID = item.id
            return opened.decoder
        } catch {
            return nil
        }
    }

    private func resolveAVAssetForWorkspace(item: MediaBinItem) async -> AVAsset? {
        if let localID = item.photoLocalIdentifier {
            return await fetchPhotoAVAsset(localIdentifier: localID)
        }
        guard FileManager.default.fileExists(atPath: item.url.path) else { return nil }
        return AVURLAsset(url: item.url)
    }

    public func generateWorkspaceFilmstripsIfNeeded() {
        let missingIDs = Set(workspaceTimeline.clips.map(\.mediaItemID)).filter { workspaceFilmstrips[$0] == nil }
        guard !missingIDs.isEmpty else { return }
        workspaceFilmstripTask?.cancel()
        workspaceFilmstripTask = Task { [weak self] in
            guard let self else { return }
            for mediaID in missingIDs {
                if Task.isCancelled { break }
                guard let item = self.mediaItems.first(where: { $0.id == mediaID }) else { continue }
                if item.assetType == .photo {
                    if let photoImg = await self.resolveWorkspacePhotoImage(for: item, maxPixelSize: 320) {
                        self.workspaceFilmstrips[mediaID] = [photoImg]
                    }
                    continue
                }
                guard let asset = await self.resolveAVAssetForWorkspace(item: item) else {
                    continue
                }
                let box = SendableAVAssetBox(asset: asset)
                let cgImages: [CGImage] = await Task.detached(priority: .utility) {
                    guard let asset = box.asset else { return [] }
                    let duration = (try? await asset.load(.duration).seconds) ?? 3.0
                    let safeDur = max(0.2, duration.isFinite ? duration : 3.0)
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 160, height: 160)
                    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
                    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
                    let count = 8
                    var results: [CGImage] = []
                    for idx in 0..<count {
                        let fraction = (Double(idx) + 0.5) / Double(count)
                        let time = CMTime(seconds: safeDur * fraction, preferredTimescale: 600)
                        if let cg = try? await generator.image(at: time).image {
                            results.append(cg)
                        }
                    }
                    return results
                }.value
                if !cgImages.isEmpty {
                    self.workspaceFilmstrips[mediaID] = cgImages.map { UIImage(cgImage: $0) }
                }
            }
        }
    }

    public var workspaceEstimatedFileSizeText: String {
        let duration = workspaceTotalDuration
        guard duration > 0.05 else { return "0 MB" }
        let baseMbps: Double
        switch exportConfig.videoResolution {
        case .uhd4K, .original:
            baseMbps = exportConfig.videoCodec == .hevc8Bit ? 38.0 : 52.0
        case .hd1080p:
            baseMbps = exportConfig.videoCodec == .hevc8Bit ? 12.0 : 18.0
        }
        let videoMbps = baseMbps * exportConfig.videoQuality.bitrateFactor
        let audioMbps = exportConfig.videoIncludeAudio ? 0.256 : 0.0
        let totalMB = ((videoMbps + audioMbps) / 8.0) * duration
        if totalMB >= 1024 {
            return String(format: "≈ %.2f GB", totalMB / 1024.0)
        } else if totalMB >= 10 {
            return String(format: "≈ %.0f MB", totalMB)
        } else {
            return String(format: "≈ %.1f MB", max(0.2, totalMB))
        }
    }

    public func resetWorkspaceExportResult() {
        workspaceExportProgress = nil
        workspaceExportErrorMessage = nil
        workspaceSavedToPhotosSuccess = false
        if let old = workspaceExportedURL {
            try? FileManager.default.removeItem(at: old)
            workspaceExportedURL = nil
        }
    }

    // MARK: - Workspace Music Track & Google Drive Catalog

    public func toggleWorkspaceOriginalAudioMuted() {
        pushWorkspaceUndoSnapshot()
        workspaceTimeline.isOriginalAudioMuted.toggle()
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast(workspaceTimeline.isOriginalAudioMuted ? "已关闭视频原声" : "已开启视频原声")
    }

    public func openWorkspaceMusicPicker(replacing: Bool = false) {
        pauseWorkspacePlayback()
        workspaceMusicErrorMessage = nil
        isReplacingWorkspaceAudioClip = replacing
        isShowingWorkspaceMusicSheet = true
        if !workspaceMusicCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           workspaceMusicCatalogTracks.isEmpty {
            refreshWorkspaceMusicCatalog()
        }
    }

    // MARK: - Adaptive Audio Beat-Sync

    public var activeBeatSyncAudioClip: WorkspaceAudioClip? {
        if let sel = selectedWorkspaceAudioClip {
            return sel
        }
        return workspaceTimeline.audioClips.first
    }

    public func openWorkspaceBeatSyncSheet() {
        pauseWorkspacePlayback()
        guard let audioClip = activeBeatSyncAudioClip else {
            showToast("请先添加一首背景音乐，再开启节拍卡点")
            openWorkspaceMusicPicker(replacing: false)
            return
        }
        selectWorkspaceAudioClip(audioClip.id)
        isShowingWorkspaceBeatSyncSheet = true
        if audioClip.beatAnalysis == nil {
            analyzeBeatsForActiveAudio(force: false)
        }
    }

    public func analyzeBeatsForActiveAudio(force: Bool = false) {
        guard let targetClip = activeBeatSyncAudioClip else { return }
        if !force, targetClip.beatAnalysis != nil { return }
        guard !isAnalyzingWorkspaceBeats else { return }
        let targetID = targetClip.id
        let localURL = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: targetClip.localRelativePath)
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            showToast("未找到本地音频文件，请重新导入音乐")
            return
        }
        isAnalyzingWorkspaceBeats = true
        Task { [weak self] in
            let analysis = await WorkspaceBeatAnalyzer.analyze(url: localURL)
            guard let self else { return }
            self.isAnalyzingWorkspaceBeats = false
            if let idx = self.workspaceTimeline.audioClips.firstIndex(where: { $0.id == targetID }) {
                self.workspaceTimeline.audioClips[idx].beatAnalysis = analysis
                self.schedulePersistActiveProject()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    public func setBeatSyncAudioEntryPoint(_ sourceStartSeconds: Double) {
        guard let targetClip = activeBeatSyncAudioClip,
              let idx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == targetClip.id }) else { return }
        let total = workspaceTimeline.audioClips[idx].sourceTotalDurationSeconds
        let clampedStart = min(max(0, sourceStartSeconds), max(0, total - 1.0))
        let currentWindow = max(2.0, workspaceTimeline.audioClips[idx].timelineDurationSeconds)
        workspaceTimeline.audioClips[idx].sourceStartSeconds = clampedStart
        workspaceTimeline.audioClips[idx].sourceEndSeconds = min(total, clampedStart + max(currentWindow, workspaceTotalDuration))
        schedulePersistActiveProject()
    }

    public func toggleWorkspaceBeatMarker(audioClipID: UUID, markerID: UUID) {
        guard let aIdx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == audioClipID }),
              var analysis = workspaceTimeline.audioClips[aIdx].beatAnalysis,
              let mIdx = analysis.markers.firstIndex(where: { $0.id == markerID }) else { return }
        analysis.markers[mIdx].isEnabled.toggle()
        workspaceTimeline.audioClips[aIdx].beatAnalysis = analysis
        schedulePersistActiveProject()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    public func applyWorkspaceBeatSync(config: WorkspaceBeatSyncConfig) {
        workspaceBeatSyncConfig = config
        guard let audioClip = activeBeatSyncAudioClip,
              let audioIdx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == audioClip.id }),
              let analysis = workspaceTimeline.audioClips[audioIdx].beatAnalysis else {
            showToast("请先完成音乐节拍分析")
            return
        }

        if config.mode == .markersOnly {
            schedulePersistActiveProject()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("已在音轨显示节拍参考点")
            return
        }

        guard !workspaceTimeline.clips.isEmpty else {
            showToast("时间线暂无片段可对齐")
            return
        }

        pauseWorkspacePlayback()
        pushWorkspaceUndoSnapshot()

        let entry = audioClip.sourceStartSeconds
        let availableAudio = max(1.0, audioClip.sourceTotalDurationSeconds - entry)
        let cutOffsets = analysis.selectedCutOffsets(
            entrySeconds: entry,
            maxWindowSeconds: availableAudio,
            config: config
        )

        guard !cutOffsets.isEmpty else {
            showToast("当前参数下未找到足够卡点，请调低高潮阈值或改用按节拍")
            return
        }

        var cursor: Double = 0
        var cutIdx = 0
        var alignedCount = 0
        var climaxTransitionCount = 0
        let offsetSec = config.visualOffsetMs / 1000.0
        let climaxTransition: WorkspaceTransitionConfig? = config.autoClimaxTransition
            ? (WorkspaceTransitionCatalog.entry(for: config.climaxTransitionEffectID, cloudEntries: cloudTransitionEntries)?.makeTransitionConfig()
                ?? WorkspaceTransitionConfig(effectID: config.climaxTransitionEffectID, name: "高潮转场", durationSeconds: 0.35))
            : nil

        for i in workspaceTimeline.clips.indices {
            let clip = workspaceTimeline.clips[i]
            let isPhoto = isWorkspaceClipPhoto(clip)
            let minDur = isPhoto ? config.minPhotoClipSeconds : config.minVideoClipSeconds

            // Advance to the next cut offset that satisfies the minimum clip duration guardrail
            while cutIdx < cutOffsets.count && (cutOffsets[cutIdx] - cursor) < minDur {
                cutIdx += 1
            }
            guard cutIdx < cutOffsets.count else { break }
            let targetEnd = cutOffsets[cutIdx]
            let targetDur = max(minDur, targetEnd - cursor)
            cutIdx += 1

            if isPhoto {
                workspaceTimeline.clips[i].speed = 1.0
                workspaceTimeline.clips[i].sourceStartSeconds = 0
                workspaceTimeline.clips[i].sourceEndSeconds = targetDur
                cursor += targetDur
                alignedCount += 1
            } else {
                let itemDuration = mediaItems.first(where: { $0.id == clip.mediaItemID })?.metadata?.durationSeconds
                let maxSourceDur = max(clip.sourceEndSeconds, itemDuration ?? clip.sourceEndSeconds)
                let availableSource = max(0.3, maxSourceDur - clip.sourceStartSeconds)
                let currentSpeed = max(0.25, clip.speed)
                let neededSource = targetDur * currentSpeed

                if neededSource <= availableSource + 0.02 {
                    workspaceTimeline.clips[i].sourceEndSeconds = min(maxSourceDur, clip.sourceStartSeconds + neededSource)
                    cursor += workspaceTimeline.clips[i].timelineDurationSeconds
                    alignedCount += 1
                } else if config.allowAutoSpeedFit {
                    // Gently slow down (no slower than 0.65x) to reach the beat cut without black frames
                    let fittedSpeed = max(0.65, min(currentSpeed, availableSource / targetDur))
                    workspaceTimeline.clips[i].speed = (fittedSpeed * 20).rounded() / 20
                    let fittedSource = min(availableSource, targetDur * workspaceTimeline.clips[i].speed)
                    workspaceTimeline.clips[i].sourceEndSeconds = min(maxSourceDur, clip.sourceStartSeconds + fittedSource)
                    cursor += workspaceTimeline.clips[i].timelineDurationSeconds
                    alignedCount += 1
                } else {
                    workspaceTimeline.clips[i].sourceEndSeconds = maxSourceDur
                    cursor += workspaceTimeline.clips[i].timelineDurationSeconds
                }
            }

            // Optionally attach punchy transition on climax peak cuts
            if let climaxTransition, i < workspaceTimeline.clips.count - 1 {
                let cutSourceTime = entry + cursor - offsetSec
                if analysis.isNearClimaxPeak(sourceTimeSeconds: cutSourceTime, tolerance: 0.28, sensitivity: config.peakSensitivity) {
                    workspaceTimeline.clips[i].setTransition(climaxTransition)
                    climaxTransitionCount += 1
                }
            }
        }

        // Sync BGM clip tail to cover the newly aligned timeline
        let newTotal = max(1.0, workspaceTotalDuration)
        let maxAudioEnd = workspaceTimeline.audioClips[audioIdx].sourceTotalDurationSeconds
        workspaceTimeline.audioClips[audioIdx].timelineStartSeconds = 0
        workspaceTimeline.audioClips[audioIdx].sourceEndSeconds = min(maxAudioEnd, entry + newTotal)

        workspacePlayheadSeconds = min(workspacePlayheadSeconds, workspaceTotalDuration)
        schedulePersistActiveProject()
        renderWorkspaceFrameAtPlayhead(accurate: true)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if climaxTransitionCount > 0 {
            showToast("已按「\(config.mode.displayName)」对齐 \(alignedCount) 个片段，并为 \(climaxTransitionCount) 处高潮自动加转场")
        } else {
            showToast("已按「\(config.mode.displayName)」对齐 \(alignedCount) 个片段（可一键撤销）")
        }
    }

    /// Returns the snapped timeline timestamp when magnetic beat-snap is active and a marker lies within `tolerance`.
    public func snapTimelineSecondsToBeatIfEnabled(_ timelineSeconds: Double, tolerance: Double = 0.10) -> Double? {
        guard workspaceBeatSyncConfig.snapToBeatsEnabled else { return nil }
        let audioClip = activeBeatSyncAudioClip ?? workspaceTimeline.audioClips.first(where: { $0.beatAnalysis != nil })
        guard let audioClip, let analysis = audioClip.beatAnalysis else { return nil }
        return analysis.nearestEnabledMarkerTimelineTime(
            near: timelineSeconds,
            audioTimelineStart: audioClip.timelineStartSeconds,
            audioSourceStart: audioClip.sourceStartSeconds,
            tolerance: tolerance
        )
    }

    /// Returns the cumulative timeline start time (seconds) for the specified video/photo clip.
    public func workspaceClipTimelineStartSeconds(id: UUID) -> Double {
        var cursor: Double = 0
        for clip in workspaceTimeline.clips {
            if clip.id == id { return cursor }
            cursor += clip.timelineDurationSeconds
        }
        return cursor
    }

    public func saveAndFetchWorkspaceMusicCatalog(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        workspaceMusicCatalogURL = trimmed
        UserDefaults.standard.set(trimmed, forKey: WorkspaceMusicStorage.catalogURLDefaultsKey)
        refreshWorkspaceMusicCatalog()
    }

    public func refreshWorkspaceMusicCatalog() {
        let source = workspaceMusicCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            workspaceMusicCatalogTracks = []
            cloudLUTEntries = []
            cloudPresetEntries = []
            cloudSmartTemplates = []
            workspaceMusicCatalogName = nil
            workspaceMusicErrorMessage = nil
            return
        }
        isLoadingWorkspaceMusicCatalog = true
        workspaceMusicErrorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let manifest = try await VeyoCloudAssetService.fetchManifest(from: source)
                self.workspaceMusicCatalogTracks = manifest.music
                self.cloudLUTEntries = manifest.luts
                self.cloudPresetEntries = manifest.presets
                self.cloudSmartTemplates = manifest.templates
                self.workspaceMusicCatalogName = manifest.name
                self.isLoadingWorkspaceMusicCatalog = false
            } catch {
                self.isLoadingWorkspaceMusicCatalog = false
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    /// Creates a new video project and auto-assembles a Workspace timeline from a Smart Template + picked Photos assets.
    /// When `customSlots` & `beatAnalysis` are supplied (Music-First Beat-Sync mode), builds a beat-synced timeline
    /// with pre-cached beat markers and optional climax transitions.
    @discardableResult
    public func applySmartTemplate(
        _ template: VeyoSmartTemplate,
        pickedItems: [PhotosPickerItem],
        selectedMusicItem: LocalMusicLibraryItem?,
        customSlots: [SmartTemplateSlot]? = nil,
        beatAnalysis: WorkspaceAudioBeatAnalysis? = nil,
        audioEntrySeconds: Double = 0,
        beatSyncConfig: WorkspaceBeatSyncConfig? = nil,
        climaxSlotIndices: Set<Int> = []
    ) async -> Bool {
        guard !pickedItems.isEmpty, !isApplyingSmartTemplate else { return false }
        isApplyingSmartTemplate = true
        importErrorMessage = nil
        defer { isApplyingSmartTemplate = false }

        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            importErrorMessage = "需要系统相册访问权限以套用智慧模板。"
            return false
        }

        let identifiers = pickedItems.compactMap(\.itemIdentifier)
        guard !identifiers.isEmpty else {
            importErrorMessage = "未能读取所选相册素材的标识符，请重试。"
            return false
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var byID: [String: PHAsset] = [:]
        fetchResult.enumerateObjects { asset, _, _ in
            if asset.mediaType == .video || asset.mediaType == .image {
                byID[asset.localIdentifier] = asset
            }
        }
        // Preserve user's selection order so picked assets map 1-to-1 to template slots
        let orderedAssets = identifiers.compactMap { byID[$0] }
        guard !orderedAssets.isEmpty else {
            importErrorMessage = "所选素材中没有可用的视频或照片。"
            return false
        }

        let activeSlots = (customSlots?.isEmpty == false) ? customSlots! : template.slots
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let projectName = "\(template.title) · \(formatter.string(from: Date()))"
        guard let created = ProjectStore.createProject(name: projectName, workflowMode: .video) else {
            importErrorMessage = "无法创建模板工程。"
            return false
        }
        refreshProjectsList()
        openProject(created)

        let climaxTransition: WorkspaceTransitionConfig? = (beatSyncConfig?.autoClimaxTransition == true)
            ? (WorkspaceTransitionCatalog.entry(
                for: beatSyncConfig?.climaxTransitionEffectID ?? "light_bloom",
                cloudEntries: cloudTransitionEntries
            )?.makeTransitionConfig()
                ?? WorkspaceTransitionConfig(effectID: beatSyncConfig?.climaxTransitionEffectID ?? "light_bloom", name: "高潮转场", durationSeconds: 0.35))
            : nil

        var addedItemIDs: [UUID] = []
        var assembledClips: [WorkspaceTimelineClip] = []
        let count = min(activeSlots.count, orderedAssets.count)

        for idx in 0..<count {
            let slot = activeSlots[idx]
            let phAsset = orderedAssets[idx]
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

            let mediaItem: MediaBinItem
            if let existing = mediaItems.first(where: { $0.photoLocalIdentifier == phAsset.localIdentifier }) {
                mediaItem = existing
            } else {
                let createdItem = MediaBinItem(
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
                mediaItems.append(createdItem)
                addedItemIDs.append(createdItem.id)
                mediaItem = createdItem
            }

            var clipSpeed = isPhoto ? 1.0 : slot.speed
            let sourceStart: Double
            let sourceEnd: Double
            if isPhoto {
                sourceStart = 0
                sourceEnd = slot.durationSeconds
            } else {
                let assetDur = max(0.5, phAsset.duration)
                let neededSrc = slot.durationSeconds * clipSpeed
                if assetDur > neededSrc + 0.4 {
                    // Skip initial shaky frames by starting ~30% into the clip
                    sourceStart = min((assetDur - neededSrc) * 0.3, assetDur - neededSrc)
                    sourceEnd = min(assetDur, sourceStart + neededSrc)
                } else if beatSyncConfig?.allowAutoSpeedFit == true && assetDur < neededSrc {
                    // Gently slow down (down to 0.65x) to hit the musical cut cleanly
                    clipSpeed = max(0.65, min(clipSpeed, assetDur / max(0.3, slot.durationSeconds)))
                    clipSpeed = (clipSpeed * 20).rounded() / 20
                    sourceStart = 0
                    sourceEnd = min(assetDur, slot.durationSeconds * clipSpeed)
                } else {
                    sourceStart = 0
                    sourceEnd = assetDur
                }
            }

            let isLast = (idx == count - 1)
            var clip = WorkspaceTimelineClip(
                mediaItemID: mediaItem.id,
                sourceStartSeconds: sourceStart,
                sourceEndSeconds: max(sourceStart + 0.3, sourceEnd),
                speed: clipSpeed,
                volume: template.muteOriginalAudio ? 0.0 : 1.0,
                transitionToNext: isLast ? .none : slot.transitionToNext,
                transitionDurationSeconds: slot.transitionDurationSeconds
            )
            if !isLast, let climaxTransition, climaxSlotIndices.contains(idx) {
                clip.setTransition(climaxTransition)
            }
            assembledClips.append(clip)
        }

        var sequence = WorkspaceTimelineSequence(
            clips: assembledClips,
            isOriginalAudioMuted: template.muteOriginalAudio,
            audioClips: []
        )

        if let musicItem = selectedMusicItem {
            var bgmClip = musicItem.makeWorkspaceAudioClip(preferredTimelineDuration: sequence.totalDurationSeconds)
            if let beatAnalysis {
                let safeEntry = min(max(0, audioEntrySeconds), max(0, bgmClip.sourceTotalDurationSeconds - 0.5))
                bgmClip.sourceStartSeconds = safeEntry
                bgmClip.sourceEndSeconds = min(
                    bgmClip.sourceTotalDurationSeconds,
                    safeEntry + max(1.0, sequence.totalDurationSeconds)
                )
                bgmClip.beatAnalysis = beatAnalysis
            }
            bgmClip.fadeInSeconds = template.musicFadeInSeconds
            bgmClip.fadeOutSeconds = template.musicFadeOutSeconds
            sequence.audioClips = [bgmClip]
        }

        if let beatSyncConfig {
            workspaceBeatSyncConfig = beatSyncConfig
        }
        workspaceTimeline = sequence
        selectedWorkspaceClipID = assembledClips.first?.id
        selectedWorkspaceAudioClipID = nil
        workspacePlayheadSeconds = 0
        workspaceUndoStack.removeAll()
        workspaceRedoStack.removeAll()

        persistActiveProject()
        enqueueMetadataAndThumbnails(for: addedItemIDs)
        switchTab(to: .workspace)
        prepareWorkspaceOnEnter()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if beatAnalysis != nil {
            showToast("已按音乐节拍卡点生成「\(template.title)」（\(assembledClips.count) 镜）")
        } else {
            showToast("已套用模板「\(template.title)」")
        }
        return true
    }

    public func downloadCloudMusicToLibrary(_ entry: WorkspaceMusicCatalogEntry) {
        downloadingMusicTrackID = entry.id
        workspaceMusicErrorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let clip = try await WorkspaceMusicStorage.importCatalogTrack(entry)
                let saved = self.musicLibrary.register(clip: clip, category: entry.category)
                self.downloadingMusicTrackID = nil
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.showToast("已下载到音乐库：\(saved.title)")
            } catch {
                self.downloadingMusicTrackID = nil
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    public func downloadAndInstallCloudLUT(_ entry: VeyoCloudLUTEntry) {
        downloadingCloudLUTID = entry.id
        workspaceMusicErrorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await VeyoCloudAssetService.downloadCloudLUTData(entry)
                let parsed = try CubeLUTParser.parse(data: data)
                let displayName = entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (parsed.title ?? "Cloud LUT")
                    : entry.title
                let saved = try VideoLUTStore.saveImportedLUTFile(
                    data: data,
                    name: displayName,
                    gridSize: parsed.size
                )
                self.importedVideoLUTs = VideoLUTStore.loadImportedLUTs()
                self.renderer?.preloadCustomLUT(id: saved.id)
                self.downloadingCloudLUTID = nil
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.showToast("已下载 LUT：\(saved.name)")
            } catch {
                self.downloadingCloudLUTID = nil
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    public func togglePreviewCatalogTrack(_ entry: WorkspaceMusicCatalogEntry) {
        if workspaceAudioPlayback.previewingTrackID == entry.id {
            workspaceAudioPlayback.stopPreview()
            return
        }
        workspaceMusicErrorMessage = nil
        if let cached = WorkspaceMusicStorage.cachedURLIfPresent(for: entry) {
            workspaceAudioPlayback.togglePreview(url: cached, trackID: entry.id)
            return
        }
        downloadingMusicTrackID = entry.id
        Task { [weak self] in
            guard let self else { return }
            do {
                let localURL = try await WorkspaceMusicStorage.downloadCatalogTrack(entry)
                self.downloadingMusicTrackID = nil
                self.workspaceAudioPlayback.togglePreview(url: localURL, trackID: entry.id)
            } catch {
                self.downloadingMusicTrackID = nil
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    public func addCatalogMusicTrack(_ entry: WorkspaceMusicCatalogEntry) {
        workspaceAudioPlayback.stopPreview()
        downloadingMusicTrackID = entry.id
        workspaceMusicErrorMessage = nil
        let preferredDur = workspaceTotalDuration > 0.5 ? workspaceTotalDuration : nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let clip = try await WorkspaceMusicStorage.importCatalogTrack(
                    entry,
                    preferredTimelineDuration: preferredDur
                )
                self.musicLibrary.register(clip: clip, category: entry.category)
                self.downloadingMusicTrackID = nil
                self.commitAddedWorkspaceAudioClip(clip)
            } catch {
                self.downloadingMusicTrackID = nil
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    public func useLibraryMusicTrackInWorkspace(_ item: LocalMusicLibraryItem) {
        workspaceAudioPlayback.stopPreview()
        let preferredDur = workspaceTotalDuration > 0.5 ? workspaceTotalDuration : nil
        let clip = item.makeWorkspaceAudioClip(preferredTimelineDuration: preferredDur)
        commitAddedWorkspaceAudioClip(clip)
    }

    public func togglePreviewLibraryItem(_ item: LocalMusicLibraryItem) {
        let url = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: item.localRelativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            workspaceMusicErrorMessage = "本地音频文件不存在，可能已被移除。"
            return
        }
        workspaceAudioPlayback.togglePreview(url: url, trackID: item.id.uuidString)
    }

    public func importMusicFromLink(
        _ rawURL: String,
        customTitle: String? = nil,
        category: String? = nil,
        addToWorkspace: Bool
    ) {
        workspaceAudioPlayback.stopPreview()
        isImportingWorkspaceAudio = true
        workspaceMusicErrorMessage = nil
        let preferredDur = (addToWorkspace && workspaceTotalDuration > 0.5) ? workspaceTotalDuration : nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let imported = try await WorkspaceMusicLinkImporter.importFromLink(
                    rawURL,
                    customTitle: customTitle,
                    preferredCategory: category,
                    preferredTimelineDuration: preferredDur
                )
                let savedItem = self.musicLibrary.register(
                    clip: imported.clip,
                    category: imported.suggestedCategory,
                    sourceURLString: imported.sourceURLString
                )
                self.isImportingWorkspaceAudio = false
                if addToWorkspace {
                    self.commitAddedWorkspaceAudioClip(imported.clip)
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.showToast("已导入音乐库：\(savedItem.title)")
                }
            } catch {
                self.isImportingWorkspaceAudio = false
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    public func importLocalAudioFileToWorkspace(url: URL, addToWorkspace: Bool = true, category: String? = nil) {
        workspaceAudioPlayback.stopPreview()
        isImportingWorkspaceAudio = true
        workspaceMusicErrorMessage = nil
        let preferredDur = (addToWorkspace && workspaceTotalDuration > 0.5) ? workspaceTotalDuration : nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let clip = try await WorkspaceMusicStorage.importLocalAudioFile(
                    from: url,
                    sourceKind: .localFile,
                    preferredTimelineDuration: preferredDur
                )
                let savedItem = self.musicLibrary.register(clip: clip, category: category)
                self.isImportingWorkspaceAudio = false
                if addToWorkspace {
                    self.commitAddedWorkspaceAudioClip(clip)
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.showToast("已导入音乐库：\(savedItem.title)")
                }
            } catch {
                self.isImportingWorkspaceAudio = false
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    public func extractVideoAudioToWorkspace(videoURL: URL, title: String? = nil, addToWorkspace: Bool = true, category: String? = nil) {
        workspaceAudioPlayback.stopPreview()
        isImportingWorkspaceAudio = true
        workspaceMusicErrorMessage = nil
        let preferredDur = (addToWorkspace && workspaceTotalDuration > 0.5) ? workspaceTotalDuration : nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let clip = try await WorkspaceMusicStorage.extractAudioFromVideo(
                    videoURL: videoURL,
                    title: title,
                    preferredTimelineDuration: preferredDur
                )
                let savedItem = self.musicLibrary.register(clip: clip, category: category)
                self.isImportingWorkspaceAudio = false
                if addToWorkspace {
                    self.commitAddedWorkspaceAudioClip(clip)
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.showToast("已提取到音乐库：\(savedItem.title)")
                }
            } catch {
                self.isImportingWorkspaceAudio = false
                self.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
    }

    /// Handles audio files sent to Veyo Mobile via iOS Share Sheet / Open In, or trip photo batches sent from WhereToGo via `veyomobile://import-trip`.
    public func handleIncomingExternalURL(_ url: URL) {
        if url.scheme?.lowercased() == "veyomobile",
           url.host?.lowercased() == "import-trip" {
            handleIncomingWhereToGoTripURL(url)
            return
        }

        guard url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        let audioExts: Set<String> = ["mp3", "m4a", "wav", "aac", "aiff", "aif", "flac", "caf"]
        guard audioExts.contains(ext) else { return }
        let shouldAddToWorkspace = (activeProject != nil && activeTab == .workspace)
        importLocalAudioFileToWorkspace(
            url: url,
            addToWorkspace: shouldAddToWorkspace,
            category: "Flow AI"
        )
    }

    /// 接收来自「玩啥儿 WhereToGo」的旅行照片深链：弹出相册选择弹窗（新建相册 / 加入已有相册 / 跳过重复）
    private func handleIncomingWhereToGoTripURL(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let queryItems = components.queryItems ?? []

        let rawTripName = queryItems.first(where: { $0.name == "trip" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tripName = rawTripName.isEmpty ? "玩啥儿旅行" : rawTripName

        var identifiers: [String] = []
        if let assetsParam = queryItems.first(where: { $0.name == "assets" })?.value,
           !assetsParam.isEmpty {
            identifiers = assetsParam
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else if queryItems.first(where: { $0.name == "pasteboard" })?.value == "1",
                  let pasted = UIPasteboard.general.string,
                  let data = pasted.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String].self, from: data) {
            identifiers = decoded.filter { !$0.isEmpty }
        }

        // 先对传入列表自身去重（保持原顺序）
        var uniqueIDs: [String] = []
        var seen = Set<String>()
        for id in identifiers where !seen.contains(id) {
            seen.insert(id)
            uniqueIDs.append(id)
        }

        guard !uniqueIDs.isEmpty else {
            importErrorMessage = "未收到可导入的旅行照片标识，请在玩啥儿中重新选择照片导出。"
            return
        }

        refreshProjectsList()
        pendingTripPhotoImport = PendingTripPhotoImport(
            tripName: tripName,
            assetIdentifiers: uniqueIDs
        )
    }

    /// 预计算某已有相册中已包含多少张相同的系统相册照片（用于在确认弹窗中提前提示重复数）
    public func duplicateCount(in project: VeyoProject, for assetIdentifiers: [String]) -> Int {
        let incoming = Set(assetIdentifiers)
        var existingIDs = Set<String>()
        for entry in project.entries {
            if case .photoLibrary(let localID, _) = entry.source {
                existingIDs.insert(localID)
            }
        }
        return incoming.intersection(existingIDs).count
    }

    public func importTripPhotosFromWhereToGo(
        destination: TripImportDestination,
        assetIdentifiers: [String],
        skipDuplicates: Bool
    ) {
        guard !assetIdentifiers.isEmpty else { return }
        pendingTripPhotoImport = nil
        isImporting = true
        importErrorMessage = nil

        let targetProject: VeyoProject
        switch destination {
        case .createNew(let rawName):
            let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = cleanName.isEmpty ? "玩啥儿旅行" : cleanName
            let created = VeyoProject(name: finalName, workflowMode: .photo)
            ProjectStore.saveProject(created)
            refreshProjectsList()
            targetProject = created

        case .existing(let projectID):
            if let existing = projects.first(where: { $0.id == projectID })
                ?? ProjectStore.loadProjects().first(where: { $0.id == projectID }) {
                targetProject = existing
            } else {
                let fallback = VeyoProject(name: "玩啥儿旅行", workflowMode: .photo)
                ProjectStore.saveProject(fallback)
                refreshProjectsList()
                targetProject = fallback
            }
        }

        if activeProject?.id != targetProject.id {
            openProject(targetProject)
        }

        Task {
            defer { isImporting = false }

            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status == .authorized || status == .limited else {
                importErrorMessage = "需要系统相册访问权限才能零拷贝接收来自玩啥儿的旅行照片。"
                return
            }

            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: assetIdentifiers, options: nil)
            var fetchedAssets: [PHAsset] = []
            fetchResult.enumerateObjects { asset, _, _ in
                if asset.mediaType == .image || asset.mediaType == .video {
                    fetchedAssets.append(asset)
                }
            }

            guard !fetchedAssets.isEmpty else {
                importErrorMessage = "未能在系统相册中找到对应的旅行照片，请确认 Veyo Mobile 已开启相册访问权限。"
                return
            }

            var addedIDs: [UUID] = []
            var skippedCount = 0

            for phAsset in fetchedAssets {
                let isPhoto = phAsset.mediaType == .image
                let resources = PHAssetResource.assetResources(for: phAsset)
                let primaryResource: PHAssetResource? = isPhoto
                    ? (resources.first(where: { $0.type == .fullSizePhoto || $0.type == .photo }) ?? resources.first)
                    : (resources.first(where: { $0.type == .video }) ?? resources.first)
                let defaultExt = isPhoto ? "HEIC" : "MOV"
                let filename = primaryResource?.originalFilename ?? "IMG_\(phAsset.localIdentifier.prefix(8)).\(defaultExt)"
                let fileSize = (primaryResource?.value(forKey: "fileSize") as? NSNumber)?.int64Value
                let captureDate = phAsset.creationDate ?? Date()

                // 重复检测：1) 同一 PHAsset.localIdentifier；2) 同文件名 + 同文件大小或 ±2 秒内同拍摄时间
                let isDuplicate = mediaItems.contains { existing in
                    if existing.photoLocalIdentifier == phAsset.localIdentifier {
                        return true
                    }
                    let sameName = existing.filename.caseInsensitiveCompare(filename) == .orderedSame
                    if sameName {
                        if let existingSize = existing.fileSizeBytes, let incomingSize = fileSize, existingSize == incomingSize {
                            return true
                        }
                        if abs(existing.captureDate.timeIntervalSince(captureDate)) <= 2.0 {
                            return true
                        }
                    }
                    return false
                }

                if isDuplicate && skipDuplicates {
                    skippedCount += 1
                    continue
                }

                let virtualURL = URL(fileURLWithPath: "/photos/\(phAsset.localIdentifier)/\(filename)")
                let formatBadge = isPhoto
                    ? PhotoSupportedFormats.formatBadge(forFileExtension: (filename as NSString).pathExtension)
                    : nil

                let item = MediaBinItem(
                    url: virtualURL,
                    filename: filename,
                    containerKind: .standardVideo,
                    assetType: isPhoto ? .photo : .video,
                    captureDate: captureDate,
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

            if !addedIDs.isEmpty {
                persistActiveProject()
                enqueueMetadataAndThumbnails(for: addedIDs)
            }

            if addedIDs.count == 1,
               let onlyID = addedIDs.first,
               let onlyItem = mediaItems.first(where: { $0.id == onlyID }) {
                await selectAndDevelop(item: onlyItem)
            } else {
                activeTab = .mediaBin
            }

            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if addedIDs.isEmpty && skippedCount > 0 {
                showToast("所选 \(skippedCount) 张照片均已存在，已全部跳过")
            } else if skippedCount > 0 {
                showToast("已导入 \(addedIDs.count) 张，跳过 \(skippedCount) 张重复照片")
            } else {
                showToast("已导入 \(addedIDs.count) 张旅行照片")
            }
        }
    }

    /// Returns all audio `localRelativePath` values currently referenced by any project's Workspace timeline.
    public func inUseMusicRelativePathsAcrossAllProjects() -> Set<String> {
        var paths = Set<String>()
        for clip in workspaceTimeline.audioClips {
            paths.insert(clip.localRelativePath)
        }
        for project in ProjectStore.loadProjects() {
            for clip in project.workspaceTimeline.audioClips {
                paths.insert(clip.localRelativePath)
            }
        }
        return paths
    }

    public func clearMusicCloudCache() {
        let freed = musicLibrary.clearCloudCache()
        let text = LocalMusicLibraryStore.formatByteSize(freed)
        showToast(freed > 0 ? "已清理云端试听缓存 \(text)" : "云端试听缓存为空")
    }

    public func cleanupUnusedLocalMusic() {
        workspaceAudioPlayback.stopPreview()
        let inUse = inUseMusicRelativePathsAcrossAllProjects()
        let result = musicLibrary.cleanupUnusedItems(inUseRelativePaths: inUse)
        if result.removedCount > 0 {
            let text = LocalMusicLibraryStore.formatByteSize(result.freedBytes)
            showToast("已清理 \(result.removedCount) 首未使用音乐，释放 \(text)")
        } else {
            showToast("没有可清理的未使用音乐")
        }
    }

    private func commitAddedWorkspaceAudioClip(_ newClip: WorkspaceAudioClip) {
        pushWorkspaceUndoSnapshot()
        var clip = newClip
        if isReplacingWorkspaceAudioClip,
           let selectedID = selectedWorkspaceAudioClipID,
           let idx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == selectedID }) {
            let existing = workspaceTimeline.audioClips[idx]
            clip.timelineStartSeconds = existing.timelineStartSeconds
            clip.volume = existing.volume
            clip.fadeInSeconds = existing.fadeInSeconds
            clip.fadeOutSeconds = existing.fadeOutSeconds
            workspaceTimeline.audioClips[idx] = clip
        } else {
            // Phase 1 single-BGM track: place cleanly at 00:00
            clip.timelineStartSeconds = 0
            workspaceTimeline.audioClips = [clip]
        }
        selectedWorkspaceAudioClipID = clip.id
        selectedWorkspaceClipID = nil
        isReplacingWorkspaceAudioClip = false
        isShowingWorkspaceMusicSheet = false
        workspaceAudioPlayback.stopTimelineAudio()
        schedulePersistActiveProject()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast("已添加音乐：\(clip.title)")
    }

    public func setSelectedWorkspaceAudioVolume(_ volume: Double, commitUndo: Bool = false) {
        guard let id = selectedWorkspaceAudioClipID,
              let idx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == id }) else { return }
        if commitUndo { pushWorkspaceUndoSnapshot() }
        workspaceTimeline.audioClips[idx].volume = min(max(volume, 0.0), 1.0)
        schedulePersistActiveProject()
    }

    public func setSelectedWorkspaceAudioFade(fadeIn: Double, fadeOut: Double, commitUndo: Bool = false) {
        guard let id = selectedWorkspaceAudioClipID,
              let idx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == id }) else { return }
        if commitUndo { pushWorkspaceUndoSnapshot() }
        workspaceTimeline.audioClips[idx].fadeInSeconds = min(max(fadeIn, 0.0), 5.0)
        workspaceTimeline.audioClips[idx].fadeOutSeconds = min(max(fadeOut, 0.0), 5.0)
        schedulePersistActiveProject()
    }

    public func trimWorkspaceAudioClip(
        id: UUID,
        newSourceStart: Double,
        newSourceEnd: Double,
        newTimelineStart: Double? = nil,
        commitUndo: Bool = false
    ) {
        guard let idx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == id }) else { return }
        if commitUndo { pushWorkspaceUndoSnapshot() }
        var clip = workspaceTimeline.audioClips[idx]
        let safeStart = min(max(0, newSourceStart), max(0, clip.sourceTotalDurationSeconds - 0.3))
        let safeEnd = min(max(safeStart + 0.3, newSourceEnd), clip.sourceTotalDurationSeconds)
        clip.sourceStartSeconds = safeStart
        clip.sourceEndSeconds = safeEnd
        if let newTimelineStart {
            clip.timelineStartSeconds = max(0, newTimelineStart)
        }
        workspaceTimeline.audioClips[idx] = clip
        schedulePersistActiveProject()
    }

    public func deleteSelectedWorkspaceAudioClip() {
        guard let id = selectedWorkspaceAudioClipID,
              let idx = workspaceTimeline.audioClips.firstIndex(where: { $0.id == id }) else { return }
        pushWorkspaceUndoSnapshot()
        workspaceTimeline.audioClips.remove(at: idx)
        selectedWorkspaceAudioClipID = nil
        selectedWorkspaceClipID = workspaceTimeline.clips.first?.id
        workspaceAudioPlayback.stopTimelineAudio()
        schedulePersistActiveProject()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast("已移除背景音乐")
    }

    public func startWorkspaceExport() {
        guard !isExportingWorkspace, !workspaceTimeline.clips.isEmpty else { return }
        pauseWorkspacePlayback()
        isExportingWorkspace = true
        workspaceExportProgress = ExportProgress(fraction: 0, framesCompleted: 0, estimatedFrames: 0, elapsedSeconds: 0)
        workspaceExportErrorMessage = nil
        workspaceSavedToPhotosSuccess = false
        if let old = workspaceExportedURL {
            try? FileManager.default.removeItem(at: old)
            workspaceExportedURL = nil
        }

        let clipsSnapshot = workspaceTimeline.clips
        let audioClipsSnapshot = workspaceTimeline.audioClips
        let textOverlaysSnapshot = workspaceTimeline.textOverlays
        let muteOriginalSnapshot = workspaceTimeline.isOriginalAudioMuted
        let preset = exportConfig.videoExportPreset
        let projectName = activeProject?.name ?? "VeyoWorkspace"
        let trimmedCustom = workspaceExportFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBase = trimmedCustom.isEmpty ? "\(projectName)_Final" : trimmedCustom

        workspaceExportTask?.cancel()
        workspaceExportTask = Task { [weak self] in
            guard let self else { return }
            do {
                var segments: [MobileVideoExporter.WorkspaceExportSegment] = []
                for clip in clipsSnapshot {
                    guard let item = self.mediaItems.first(where: { $0.id == clip.mediaItemID }) else {
                        continue
                    }
                    if item.assetType == .photo {
                        if let photoUI = await self.resolveWorkspacePhotoImage(for: item, maxPixelSize: 3840),
                           let cg = photoUI.cgImage {
                            segments.append(MobileVideoExporter.WorkspaceExportSegment(
                                stillImage: cg,
                                durationSeconds: clip.timelineDurationSeconds
                            ))
                        }
                    } else if let asset = await self.resolveAVAssetForWorkspace(item: item) {
                        let grade = self.effectiveVideoGrade(for: item.id)
                        segments.append(MobileVideoExporter.WorkspaceExportSegment(
                            asset: asset,
                            grade: grade,
                            sourceStartSeconds: clip.sourceStartSeconds,
                            sourceEndSeconds: clip.sourceEndSeconds,
                            speed: clip.speed,
                            volume: clip.volume,
                            metadata: item.metadata
                        ))
                    }
                }
                guard !segments.isEmpty else {
                    self.isExportingWorkspace = false
                    self.workspaceExportErrorMessage = "时间线中没有可导出的有效素材片段。"
                    return
                }

                var audioSegments: [MobileVideoExporter.WorkspaceExportAudioSegment] = []
                for audioClip in audioClipsSnapshot {
                    let audioURL = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: audioClip.localRelativePath)
                    guard FileManager.default.fileExists(atPath: audioURL.path) else { continue }
                    let audioAsset = AVURLAsset(url: audioURL)
                    audioSegments.append(MobileVideoExporter.WorkspaceExportAudioSegment(
                        asset: audioAsset,
                        timelineStartSeconds: audioClip.timelineStartSeconds,
                        sourceStartSeconds: audioClip.sourceStartSeconds,
                        sourceEndSeconds: audioClip.sourceEndSeconds,
                        volume: audioClip.volume,
                        fadeInSeconds: audioClip.fadeInSeconds,
                        fadeOutSeconds: audioClip.fadeOutSeconds
                    ))
                }

                guard let activeRenderer = self.renderer else {
                    self.isExportingWorkspace = false
                    self.workspaceExportErrorMessage = "渲染引擎未就绪，无法导出。"
                    return
                }

                let safeBase = rawBase
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                let outURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(safeBase).mp4")

                let exporter = MobileVideoExporter(renderer: activeRenderer)
                let finalURL = try await exporter.exportTimeline(
                    segments: segments,
                    audioSegments: audioSegments,
                    textOverlays: textOverlaysSnapshot,
                    muteOriginalAudio: muteOriginalSnapshot,
                    outputURL: outURL,
                    preset: preset
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.workspaceExportProgress = progress
                    }
                }
                self.workspaceExportedURL = finalURL
                self.isExportingWorkspace = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch is CancellationError {
                self.isExportingWorkspace = false
                self.workspaceExportProgress = nil
            } catch {
                self.isExportingWorkspace = false
                self.workspaceExportErrorMessage = error.localizedDescription
            }
        }
    }

    public func cancelWorkspaceExport() {
        workspaceExportTask?.cancel()
        workspaceExportTask = nil
        isExportingWorkspace = false
    }

    public func saveExportedWorkspaceVideoToPhotos() {
        guard let url = workspaceExportedURL else { return }
        Task { [weak self] in
            guard let self else { return }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                self.workspaceExportErrorMessage = "请在系统设置中允许微影保存视频到相册。"
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
                self.workspaceSavedToPhotosSuccess = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.showToast("已保存成片到相册")
            } catch {
                self.workspaceExportErrorMessage = error.localizedDescription
            }
        }
    }
}

public struct PendingTripPhotoImport: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let tripName: String
    public let assetIdentifiers: [String]

    public init(id: UUID = UUID(), tripName: String, assetIdentifiers: [String]) {
        self.id = id
        self.tripName = tripName
        self.assetIdentifiers = assetIdentifiers
    }
}

public enum TripImportDestination: Equatable, Sendable {
    case createNew(name: String)
    case existing(projectID: UUID)
}
