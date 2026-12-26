import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore
import VeyoPhotoEngine

struct DarkroomRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel = DarkroomViewModel()
    @State private var isShowingFileImporter = false
    @State private var isPickingCompanionProxy = false
    @State private var isRelinkingFolder = false
    @State private var isImportingCubeLUT = false
    @State private var isShowingPhotosPicker = false
    @State private var isShowingSmartFilter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var videoPagingOffset: CGFloat = 0
    @State private var isAnimatingVideoPageCommit: Bool = false
    @State private var videoDragAxisLocked: Bool = false
    @State private var videoLandscapeDeckMode: VideoDevelopDeckMode = .lut
    @State private var isVideoLandscapeInspectorVisible: Bool = true

    private static let importContentTypes: [UTType] = {
        var types: [UTType] = [.folder, .movie, .mpeg4Movie, .quickTimeMovie]
        if let crmDeclared = UTType("com.canon.cinema-raw-light") {
            types.append(crmDeclared)
        } else if let crmExt = UTType(filenameExtension: "crm") {
            types.append(crmExt)
        }
        for photoType in PhotoSupportedFormats.importUTTypes where !types.contains(photoType) {
            types.append(photoType)
        }
        return types
    }()

    private static let cubeLUTContentTypes: [UTType] = {
        var types: [UTType] = []
        if let cubeType = UTType(filenameExtension: "cube") {
            types.append(cubeType)
        }
        types.append(.plainText)
        types.append(.data)
        return types
    }()

    var body: some View {
        Group {
            if viewModel.isFullscreenPreviewPresented {
                FullscreenPreviewView(viewModel: viewModel)
            } else if let project = viewModel.activeProject {
                projectWorkspace(project: project)
            } else {
                ProjectsHomeView(viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            VeyoTheme.canvas
                .ignoresSafeArea()
        }
        .overlay {
            if viewModel.isImporting || viewModel.isScanningFolder {
                ZStack {
                    VeyoTheme.canvas.opacity(0.68)
                        .ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(VeyoTheme.accent)
                            .scaleEffect(1.2)
                        Text(viewModel.isScanningFolder ? "正在扫描文件夹索引…" : "正在加载...")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(VeyoTheme.textPrimary)
                    }
                    .padding(24)
                    .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(VeyoTheme.border, lineWidth: 1)
                    )
                }
            }

            if let toast = viewModel.toastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.7), lineWidth: 1))
                        .padding(.top, 56)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.toastMessage)
        .onChange(of: scenePhase) { _, newPhase in
            viewModel.handleScenePhaseChange(newPhase)
        }
        .onChange(of: viewModel.selectedClipID) { _, _ in
            if !isAnimatingVideoPageCommit {
                videoPagingOffset = 0
            }
            videoDragAxisLocked = false
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: isRelinkingFolder
                ? [.folder]
                : (isPickingCompanionProxy
                    ? [.movie, .mpeg4Movie, .quickTimeMovie]
                    : (isImportingCubeLUT
                        ? Self.cubeLUTContentTypes
                        : Self.importContentTypes)),
            allowsMultipleSelection: !isPickingCompanionProxy && !isRelinkingFolder
        ) { result in
            switch result {
            case .success(let urls):
                if isRelinkingFolder {
                    if let url = urls.first {
                        viewModel.relinkWithFolder(url: url)
                    }
                } else if isPickingCompanionProxy {
                    if let url = urls.first {
                        viewModel.importCompanionProxyFromFilePicker(url: url)
                    }
                } else if isImportingCubeLUT {
                    viewModel.importCubeLUTs(from: urls)
                } else {
                    viewModel.importFromFilePicker(urls: urls)
                }
            case .failure(let error):
                viewModel.importErrorMessage = "文件选择失败：\(error.localizedDescription)"
            }
            isPickingCompanionProxy = false
            isRelinkingFolder = false
            isImportingCubeLUT = false
        }
        .photosPicker(
            isPresented: $isShowingPhotosPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: 20,
            matching: .any(of: [.videos, .images]),
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            selectedPhotoItems = []
            viewModel.importFromPhotosItems(newItems)
        }
        .sheet(isPresented: $viewModel.isShowingExportSheet) {
            ExportSheetView(viewModel: viewModel)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isShowingPhotoExportSheet) {
            PhotoExportSheetView(viewModel: viewModel)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isShowingWorkspaceExportSheet) {
            WorkspaceExportSheetView(viewModel: viewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isShowingWorkspaceAddSheet) {
            WorkspaceAddClipsSheet(viewModel: viewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isShowingWorkspaceMusicSheet) {
            WorkspaceMusicSheetView(viewModel: viewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isShowingWorkspaceBeatSyncSheet) {
            WorkspaceBeatSyncSheetView(viewModel: viewModel)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .onOpenURL { url in
            viewModel.handleIncomingExternalURL(url)
        }
        .sheet(
            isPresented: $viewModel.isVideoSmartGradeSheetPresented,
            onDismiss: { viewModel.handleVideoSmartGradeSheetDismissed() }
        ) {
            VideoSmartGradeSheetView(viewModel: viewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $isShowingSmartFilter) {
            PhotoSmartFilterView(viewModel: viewModel)
        }
        .alert("提示", isPresented: Binding(
            get: { viewModel.importErrorMessage != nil || viewModel.engineStartupError != nil },
            set: { if !$0 { viewModel.importErrorMessage = nil; viewModel.engineStartupError = nil } }
        )) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(viewModel.importErrorMessage ?? viewModel.engineStartupError ?? "")
        }
    }

    private func projectWorkspace(project: VeyoProject) -> some View {
        GeometryReader { screenGeo in
            let isLandscape = screenGeo.size.width > screenGeo.size.height
            let hideTopBar = isLandscape && (viewModel.activeTab == .develop || viewModel.activeTab == .workspace || viewModel.activeTab == .export)

            VStack(spacing: hideTopBar ? 0 : 8) {
                if !hideTopBar {
                    TopBarInfoView(
                        projectName: project.name,
                        activeTab: Binding(
                            get: { viewModel.activeTab },
                            set: { viewModel.switchTab(to: $0) }
                        ),
                        availableTabs: viewModel.availableWorkspaceTabs,
                        itemCount: viewModel.mediaItems.count,
                        canExport: viewModel.canExport,
                        showSmartFilter: (viewModel.activeTab == .mediaBin || viewModel.activeTab == .screening)
                            && (viewModel.activeProjectWorkflowMode == .photo || viewModel.mediaItems.contains { $0.assetType == .photo }),
                        onBackToProjects: {
                            viewModel.closeActiveProject()
                        },
                        onImportFiles: {
                            isPickingCompanionProxy = false
                            isRelinkingFolder = false
                            isImportingCubeLUT = false
                            isShowingFileImporter = true
                        },
                        onImportPhotos: {
                            isShowingPhotosPicker = true
                        },
                        onOpenSmartFilter: {
                            isShowingSmartFilter = true
                        },
                        onExport: {
                            viewModel.prepareExportSheet()
                        }
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                }

                switch viewModel.activeTab {
                case .screening:
                    ScreeningWorkspaceView(
                        viewModel: viewModel,
                        onOpenSmartFilter: { isShowingSmartFilter = true },
                        onImportFiles: {
                            isPickingCompanionProxy = false
                            isRelinkingFolder = false
                            isImportingCubeLUT = false
                            isShowingFileImporter = true
                        },
                        onImportPhotos: {
                            isShowingPhotosPicker = true
                        }
                    )
                    .transition(.opacity)
                case .mediaBin:
                    MediaBinView(
                        viewModel: viewModel,
                        onImportFolderOrFiles: {
                            isPickingCompanionProxy = false
                            isRelinkingFolder = false
                            isImportingCubeLUT = false
                            isShowingFileImporter = true
                        },
                        onImportPhotos: {
                            isShowingPhotosPicker = true
                        },
                        onRelinkFolder: {
                            isPickingCompanionProxy = false
                            isRelinkingFolder = true
                            isImportingCubeLUT = false
                            isShowingFileImporter = true
                        }
                    )
                    .transition(.opacity)
                case .develop:
                    if viewModel.activeAssetType == .photo {
                        PhotoDevelopView(viewModel: viewModel, offlineOverlay: AnyView(offlineOverlayCard))
                            .transition(.opacity)
                    } else {
                        developWorkspace(isLandscape: isLandscape, containerWidth: screenGeo.size.width)
                    }
                case .workspace:
                    WorkspaceTimelineView(viewModel: viewModel)
                case .export:
                    if viewModel.activeProjectWorkflowMode == .video {
                        VideoWorkflowExportView(viewModel: viewModel)
                    } else {
                        ExportHubView(
                            viewModel: viewModel,
                            onRelinkFolder: {
                                isPickingCompanionProxy = false
                                isRelinkingFolder = true
                                isImportingCubeLUT = false
                                isShowingFileImporter = true
                            }
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var videoLandscapeToolbarItems: [DevelopToolbarItem] {
        let hasAnyLUTChange = viewModel.grade.inputProfile != .off || viewModel.grade.lookPresetID != nil
        let hasAnyFilterChange = viewModel.activeVideoFilmLookID != nil
        let hasGradeChange = !viewModel.grade.basic.isDefault
            || viewModel.grade.toneCurve != .default
            || viewModel.grade.colorMixer != .default
            || viewModel.grade.pointColor != .default
            || !viewModel.grade.effects.isDefault
        let isVideoTrimmed = viewModel.grade.trimRange.isTrimmed(forDuration: viewModel.durationSeconds)
        let isEnabled = viewModel.hasPlayableVideo
        let hasSelectedItem = viewModel.selectedClipID != nil
        let rating = viewModel.activeItemRating

        return [
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.lut.rawValue,
                title: "LUT",
                icon: "cube.transparent",
                isModified: hasAnyLUTChange,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.filter.rawValue,
                title: "滤镜",
                icon: "camera.filters",
                isModified: hasAnyFilterChange,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.grade.rawValue,
                title: "调色",
                icon: "slider.horizontal.3",
                isModified: hasGradeChange,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.denoise.rawValue,
                title: "降噪",
                icon: "sparkles",
                isModified: viewModel.grade.denoise.hasActiveEffect,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.trim.rawValue,
                title: "剪辑",
                icon: "scissors",
                isModified: isVideoTrimmed,
                isDisabled: !isEnabled
            ),
            DevelopToolbarItem(
                id: VideoDevelopDeckMode.rating.rawValue,
                title: "评分",
                icon: rating > 0 ? "star.fill" : "star",
                isModified: rating > 0,
                isDisabled: !hasSelectedItem,
                iconTint: rating > 0 ? VeyoTheme.ratingStar : nil
            )
        ]
    }

    @ViewBuilder
    private var videoLandscapeInspectorHeaderAction: some View {
        let isEnabled = viewModel.hasPlayableVideo
        switch videoLandscapeDeckMode {
        case .lut:
            let changed = viewModel.grade.inputProfile != .off || viewModel.grade.lookPresetID != nil
            Button("重置 LUT") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.resetVideoLUT()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(changed ? VeyoTheme.accent : VeyoTheme.textMuted)
            .disabled(!isEnabled || !changed)
        case .filter:
            let changed = viewModel.activeVideoFilmLookID != nil
            Button("清除滤镜") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.clearVideoFilmLook()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(changed ? VeyoTheme.accent : VeyoTheme.textMuted)
            .disabled(!isEnabled || !changed)
        case .grade:
            if viewModel.selectedVideoGradeSubTab == .basic {
                let changed = !viewModel.grade.basic.isDefault
                Button("全部重置") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.resetAllParameters()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(changed ? VeyoTheme.accent : VeyoTheme.textMuted)
                .disabled(!isEnabled || !changed)
            } else if viewModel.selectedVideoGradeSubTab == .effects {
                let changed = !viewModel.grade.effects.isDefault
                Button("重置特效") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.resetVideoEffects()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(changed ? VeyoTheme.accent : VeyoTheme.textMuted)
                .disabled(!isEnabled || !changed)
            }
        case .denoise:
            let changed = viewModel.grade.denoise.hasActiveEffect
            Button("重置降噪") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.resetVideoDenoise()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(changed ? VeyoTheme.accent : VeyoTheme.textMuted)
            .disabled(!isEnabled || !changed)
        case .trim:
            let trimmed = viewModel.grade.trimRange.isTrimmed(forDuration: viewModel.durationSeconds)
            Button("重置剪辑") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.resetVideoTrimRange()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(trimmed ? VeyoTheme.accent : VeyoTheme.textMuted)
            .disabled(!isEnabled || !trimmed)
        case .rating:
            EmptyView()
        }
    }

    private func videoLandscapeTopHUD(meta: VideoClipMetadata) -> some View {
        HStack(spacing: 6) {
            DevelopLandscapeTabSwitcher(
                activeTab: viewModel.activeTab,
                availableTabs: viewModel.availableWorkspaceTabs,
                onSelect: { viewModel.switchTab(to: $0) }
            )

            if let posText = viewModel.currentMediaPositionText {
                DevelopLandscapeMediaStepper(
                    positionText: posText,
                    badgeText: viewModel.crmStatus?.metadata.compactBadgeText ?? meta.compactBadgeText,
                    hasPrevious: viewModel.hasPreviousMediaItem,
                    hasNext: viewModel.hasNextMediaItem,
                    onPrevious: { viewModel.navigateRelative(offset: -1) },
                    onNext: { viewModel.navigateRelative(offset: 1) }
                )
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Menu {
                    Button {
                        viewModel.copyActiveVideoGrade()
                    } label: {
                        Label("复制视频调色", systemImage: "doc.on.doc")
                    }
                    Button {
                        viewModel.pasteCopiedVideoGrade()
                    } label: {
                        if let src = viewModel.copiedVideoGradeSourceName {
                            Label("粘贴视频调色（\(src)）", systemImage: "doc.on.clipboard")
                        } else {
                            Label("粘贴视频调色", systemImage: "doc.on.clipboard")
                        }
                    }
                    .disabled(viewModel.copiedVideoGrade == nil)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(viewModel.copiedVideoGrade != nil ? VeyoTheme.accent : VeyoTheme.textPrimary)
                        .frame(width: 28, height: 28)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)

                Button {
                    OrientationManager.shared.toggleManualLandscape(currentlyLandscape: true)
                } label: {
                    Image(systemName: "rectangle.portrait.rotate")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .frame(width: 28, height: 28)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换竖屏")

                Button {
                    viewModel.prepareExportSheet()
                } label: {
                    Text("导出")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canExport)
                .opacity(viewModel.canExport ? 1 : 0.45)
            }
        }
    }

    @ViewBuilder
    private func developWorkspace(isLandscape: Bool, containerWidth: CGFloat) -> some View {
        if isLandscape {
            DevelopLandscapeStudioShell(
                containerWidth: containerWidth,
                activeToolID: videoLandscapeDeckMode.rawValue,
                activeToolTitle: videoLandscapeDeckMode.title,
                toolItems: videoLandscapeToolbarItems,
                isInspectorVisible: $isVideoLandscapeInspectorVisible,
                onSelectTool: { id in
                    guard let mode = VideoDevelopDeckMode(rawValue: id) else { return }
                    withAnimation(.developPanelSpring) {
                        videoLandscapeDeckMode = mode
                    }
                },
                canvas: {
                    VStack(spacing: 4) {
                        viewportArea
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        DevelopZoomableTimelineView(viewModel: viewModel)
                    }
                },
                topHUD: {
                    if let meta = viewModel.metadata {
                        videoLandscapeTopHUD(meta: meta)
                    }
                },
                inspectorHeaderAction: {
                    videoLandscapeInspectorHeaderAction
                },
                inspectorBody: {
                    videoGradingControlsDeck(forceExpanded: true, isLandscapeInspector: true)
                }
            )
        } else {
            VStack(spacing: 8) {
                if let meta = viewModel.metadata {
                    developClipHeader(meta: meta, isLandscape: false)
                        .padding(.horizontal, 14)
                }

                viewportArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 12)

                DevelopZoomableTimelineView(viewModel: viewModel)

                videoGradingControlsDeck(forceExpanded: false, isLandscapeInspector: false)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
    }

    private func videoGradingControlsDeck(forceExpanded: Bool, isLandscapeInspector: Bool = false) -> some View {
        GradingControlsDeckView(
            grade: viewModel.grade,
            selectedParameter: $viewModel.selectedParameter,
            selectedGradeSubTab: $viewModel.selectedVideoGradeSubTab,
            selectedCurveChannel: $viewModel.selectedVideoCurveChannel,
            selectedHSLBand: $viewModel.selectedVideoHSLBand,
            selectedPointColorID: $viewModel.selectedVideoPointColorID,
            importedLUTs: viewModel.importedVideoLUTs,
            userVideoPresets: viewModel.userVideoPresets,
            videoFilterThumbnails: viewModel.videoFilterThumbnails,
            videoHistogram: viewModel.activeVideoHistogram,
            rating: viewModel.activeItemRating,
            durationSeconds: viewModel.durationSeconds,
            currentTimeSeconds: viewModel.currentTimeSeconds,
            fps: viewModel.metadata?.nominalFrameRate ?? 24.0,
            isPlaying: viewModel.isPlaying,
            trimFilmstrip: viewModel.videoTrimFilmstrip,
            isDrawerExpanded: forceExpanded ? true : viewModel.isDevelopDrawerExpanded,
            isEnabled: viewModel.hasPlayableVideo,
            hasSelectedItem: viewModel.selectedClipID != nil,
            isSamplingPointColor: viewModel.isSamplingVideoPointColor,
            isVisualizingPointColorRange: viewModel.isVisualizingVideoPointColorRange,
            onToggleDrawer: { expanded in
                withAnimation(.developPanelSpring) {
                    viewModel.setDevelopDrawerExpanded(expanded)
                }
            },
            onSetRating: { viewModel.setActiveItemRating($0) },
            onSelectProfile: { viewModel.setInputProfile($0) },
            onSelectLookPreset: { viewModel.setVideoLookPreset($0) },
            onChangeLUTIntensity: { viewModel.updateVideoLUTIntensity($0) },
            onResetLUT: { viewModel.resetVideoLUT() },
            onImportCubeLUT: {
                isPickingCompanionProxy = false
                isRelinkingFolder = false
                isImportingCubeLUT = true
                isShowingFileImporter = true
            },
            onDeleteCustomLUT: { viewModel.deleteImportedVideoLUT($0) },
            onChangeValue: { viewModel.updateSelectedParameterValue($0) },
            onResetSelected: { viewModel.resetSelectedParameter() },
            onResetAll: { viewModel.resetAllParameters() },
            onSelectGradeSubTab: { viewModel.setVideoGradeSubTab($0) },
            onChangeToneCurve: { viewModel.setVideoToneCurve($0) },
            onChangeColorMixer: { viewModel.setVideoColorMixer($0) },
            onChangePointColor: { viewModel.setVideoPointColor($0) },
            onToggleSamplingPointColor: { viewModel.setSamplingVideoPointColor($0) },
            onToggleVisualizePointColorRange: { viewModel.toggleVisualizeVideoPointColorRange() },
            onSelectPointColorSwatch: { viewModel.selectVideoPointColorSwatch(id: $0) },
            onDeletePointColorSwatch: { viewModel.deleteVideoPointColorSwatch(id: $0) },
            onResetPointColor: { viewModel.resetAllVideoPointColor() },
            onCommitColorTools: { viewModel.commitVideoColorTools() },
            onUpdateEffects: { viewModel.updateVideoEffects($0) },
            onResetEffects: { viewModel.resetVideoEffects() },
            onCommitEffects: { viewModel.commitVideoEffects() },
            onLoadTrimFilmstrip: { viewModel.ensureVideoTrimFilmstripLoaded() },
            onTogglePlay: { viewModel.togglePlayPause() },
            onUpdateTrimRange: { start, end, preview in
                viewModel.updateVideoTrimRange(start: start, end: end, previewTime: preview)
            },
            onCommitTrimRange: { preview in
                viewModel.commitVideoTrimRange(previewTime: preview)
            },
            onScrubStart: { viewModel.beginScrubbing() },
            onScrubChange: { viewModel.scrub(to: $0) },
            onScrubEnd: { viewModel.endScrubbing(at: $0) },
            onSetTrimStartToCurrent: { viewModel.setVideoTrimStartToCurrentTime() },
            onSetTrimEndToCurrent: { viewModel.setVideoTrimEndToCurrentTime() },
            onResetTrimRange: { viewModel.resetVideoTrimRange() },
            activeFilmLookID: viewModel.activeVideoFilmLookID,
            filmLookIntensity: viewModel.videoFilmLookIntensity,
            filmLookPreserveBalance: viewModel.videoFilmLookPreserveBalance,
            onSelectFilmLook: { viewModel.applyVideoFilmLook($0) },
            onClearFilmLook: { viewModel.clearVideoFilmLook() },
            onChangeFilmLookIntensity: { viewModel.updateVideoFilmLookIntensity($0) },
            onToggleFilmLookPreserveBalance: { viewModel.toggleVideoFilmLookPreserveBalance() },
            onSaveCustomVideoPreset: { viewModel.saveCurrentVideoGradeAsPreset(name: $0) },
            onRenameCustomVideoPreset: { id, name in viewModel.renameUserVideoPreset(id: id, newName: name) },
            onDeleteCustomVideoPreset: { viewModel.deleteUserVideoPreset(id: $0) },
            onEnsureVideoFilterThumbnails: { viewModel.generateVideoFilterThumbnailsIfNeeded() },
            onOpenSmartGrade: { viewModel.openVideoSmartGradeSheet() },
            videoNoiseAnalysis: viewModel.videoNoiseAnalysis,
            isAnalyzingVideoNoise: viewModel.isAnalyzingVideoNoise,
            videoCoreMLSlotStatus: viewModel.videoAIDenoiseCoreMLSlotStatus,
            onUpdateDenoise: { viewModel.updateVideoDenoise($0) },
            onResetDenoise: { viewModel.resetVideoDenoise() },
            onAnalyzeVideoNoise: { viewModel.analyzeActiveVideoNoise() },
            isLandscapeInspector: isLandscapeInspector,
            externalMode: isLandscapeInspector ? videoLandscapeDeckMode : nil
        )
    }

    private func developClipHeader(meta: VideoClipMetadata, isLandscape: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                viewModel.switchTab(to: .mediaBin)
            } label: {
                Label("Media Bin", systemImage: "chevron.left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }

            Text(meta.filename)
                .font(.caption2.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if let posText = viewModel.currentMediaPositionText {
                Text(posText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }

            Text(viewModel.crmStatus?.metadata.compactBadgeText ?? meta.compactBadgeText)
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(VeyoTheme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                .lineLimit(1)

            Menu {
                Button {
                    viewModel.copyActiveVideoGrade()
                } label: {
                    Label("复制视频调色", systemImage: "doc.on.doc")
                }
                Button {
                    viewModel.pasteCopiedVideoGrade()
                } label: {
                    if let src = viewModel.copiedVideoGradeSourceName {
                        Label("粘贴视频调色（\(src)）", systemImage: "doc.on.clipboard")
                    } else {
                        Label("粘贴视频调色", systemImage: "doc.on.clipboard")
                    }
                }
                .disabled(viewModel.copiedVideoGrade == nil)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(viewModel.copiedVideoGrade != nil ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                OrientationManager.shared.toggleManualLandscape(currentlyLandscape: isLandscape)
            } label: {
                Image(systemName: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isLandscape ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isLandscape ? "切换竖屏" : "横屏编辑")

            if isLandscape {
                Button {
                    viewModel.prepareExportSheet()
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canExport)
                .opacity(viewModel.canExport ? 1 : 0.45)
            }
        }
    }

    @ViewBuilder
    private var viewportArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(VeyoTheme.canvas)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )

            GeometryReader { proxy in
                let pageStep = proxy.size.width + DevelopPagingPhysics.pageSpacing

                ZStack {
                    if let prevItem = viewModel.previousMediaItem, videoPagingOffset > 0.5 {
                        DevelopNeighborPreviewCard(
                            item: prevItem,
                            image: viewModel.developPreviewImage(for: prevItem.id),
                            padding: 0
                        )
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .offset(x: videoPagingOffset - pageStep)
                    }

                    currentVideoViewportContent
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .offset(x: videoPagingOffset)

                    if let nextItem = viewModel.nextMediaItem, videoPagingOffset < -0.5 {
                        DevelopNeighborPreviewCard(
                            item: nextItem,
                            image: viewModel.developPreviewImage(for: nextItem.id),
                            padding: 0
                        )
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .offset(x: videoPagingOffset + pageStep)
                    }

                    if viewModel.isSamplingVideoPointColor,
                       let samplingImage = viewModel.videoSamplingPreviewImage {
                        let imageRect = aspectFitRect(
                            aspect: viewModel.videoSamplingContentAspect,
                            in: proxy.size
                        )
                        PointColorLoupeOverlay(
                            previewImage: samplingImage,
                            imageRect: imageRect,
                            containerSize: proxy.size,
                            onSampled: { hsl in
                                viewModel.addVideoPointColorSwatch(hsl: hsl)
                            }
                        )
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            guard !isAnimatingVideoPageCommit, !viewModel.isSamplingVideoPointColor else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if !videoDragAxisLocked {
                                let dist = hypot(dx, dy)
                                guard dist > 8 else { return }
                                if abs(dx) > abs(dy) * 1.15 {
                                    videoDragAxisLocked = true
                                } else {
                                    return
                                }
                            }
                            videoPagingOffset = DevelopPagingPhysics.dampedOffset(
                                rawX: dx,
                                hasPrevious: viewModel.hasPreviousMediaItem,
                                hasNext: viewModel.hasNextMediaItem
                            )
                        }
                        .onEnded { value in
                            guard videoDragAxisLocked else { return }
                            videoDragAxisLocked = false
                            commitVideoPaging(
                                rawX: value.translation.width,
                                predictedX: value.predictedEndTranslation.width,
                                canvasWidth: proxy.size.width
                            )
                        }
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            if let crm = viewModel.crmStatus, crm.activeProxyFilename != nil {
                VStack {
                    HStack {
                        Label("代理调色：\(crm.activeProxyFilename ?? "")", systemImage: "film.stack")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(VeyoTheme.surface.opacity(0.9), in: Capsule())
                            .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                        Spacer()
                    }
                    .padding(12)
                    Spacer()
                }
            }

            if viewModel.hasPlayableVideo && viewModel.activeClipAvailability == .available {
                if viewModel.isBeforeAfterHeld {
                    VStack {
                        Text("原图")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(VeyoTheme.surface.opacity(0.92), in: Capsule())
                            .overlay(Capsule().stroke(VeyoTheme.accent, lineWidth: 1))
                            .padding(.top, 10)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                if viewModel.isVideoHistogramVisible {
                    FloatingPhotoHistogramOverlay(
                        histogram: viewModel.activeVideoRGBHistogram,
                        showShadowClipping: false,
                        showHighlightClipping: false,
                        onToggleShadowClipping: {},
                        onToggleHighlightClipping: {}
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                viewModel.toggleVideoHistogram()
                            }
                        } label: {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(viewModel.isVideoHistogramVisible ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                .frame(width: 32, height: 32)
                                .background(
                                    viewModel.isVideoHistogramVisible
                                        ? VeyoTheme.accent
                                        : VeyoTheme.surface.opacity(0.88),
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().stroke(
                                        viewModel.isVideoHistogramVisible ? VeyoTheme.accent : VeyoTheme.border,
                                        lineWidth: 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(viewModel.isVideoHistogramVisible ? "隐藏直方图" : "显示直方图")

                        Button {
                            viewModel.toggleBeforeAfter()
                        } label: {
                            Image(systemName: "rectangle.lefthalf.inset.filled")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(viewModel.isBeforeAfterHeld ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                .frame(width: 32, height: 32)
                                .background(
                                    viewModel.isBeforeAfterHeld
                                        ? VeyoTheme.accent
                                        : VeyoTheme.surface.opacity(0.88),
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().stroke(
                                        viewModel.isBeforeAfterHeld ? VeyoTheme.accent : VeyoTheme.border,
                                        lineWidth: 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(viewModel.isBeforeAfterHeld ? "退出原图对比" : "对比原图")

                        Button {
                            viewModel.enterFullscreenPreview()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .frame(width: 32, height: 32)
                                .background(VeyoTheme.surface.opacity(0.88), in: Circle())
                                .overlay(Circle().stroke(VeyoTheme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("全屏预览")
                    }
                    .padding(10)
                }
            }
        }
    }

    @ViewBuilder
    private var currentVideoViewportContent: some View {
        if viewModel.activeClipAvailability == .missing {
            offlineOverlayCard
        } else if viewModel.isTransitioningVideoFrame {
            ZStack {
                VeyoTheme.canvas
                if let clipID = viewModel.selectedClipID,
                   let poster = viewModel.developPreviewImage(for: clipID) {
                    Image(uiImage: poster)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView()
                        .tint(VeyoTheme.accent)
                }
            }
        } else if viewModel.hasPlayableVideo, let renderer = viewModel.renderer {
            MetalPreviewView(renderer: renderer)
        } else if let crm = viewModel.crmStatus {
            CRMStatusCardView(
                status: crm,
                onLoadDetectedProxy: { proxyURL in
                    viewModel.loadDetectedCompanionProxy(proxyURL)
                },
                onPickCompanionProxy: {
                    isPickingCompanionProxy = true
                    isRelinkingFolder = false
                    isImportingCubeLUT = false
                    isShowingFileImporter = true
                }
            )
        } else {
            VStack(spacing: 14) {
                Image("VeyoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text("尚未选择调色片段")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Button {
                    viewModel.switchTab(to: .mediaBin)
                } label: {
                    Label("前往 Media Bin 选择或导入素材", systemImage: "rectangle.grid.2x2")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
            }
            .padding(24)
        }
    }

    private func aspectFitRect(aspect: CGFloat, in container: CGSize) -> CGRect {
        let safeAspect = max(0.01, aspect)
        let containerAspect = container.width / max(1, container.height)
        let drawSize: CGSize
        if containerAspect > safeAspect {
            let h = container.height
            drawSize = CGSize(width: h * safeAspect, height: h)
        } else {
            let w = container.width
            drawSize = CGSize(width: w, height: w / safeAspect)
        }
        return CGRect(
            x: (container.width - drawSize.width) * 0.5,
            y: (container.height - drawSize.height) * 0.5,
            width: drawSize.width,
            height: drawSize.height
        )
    }

    private func commitVideoPaging(rawX: CGFloat, predictedX: CGFloat, canvasWidth: CGFloat) {
        let dir = DevelopPagingPhysics.commitDirection(
            rawX: rawX,
            predictedX: predictedX,
            canvasWidth: canvasWidth,
            hasPrevious: viewModel.hasPreviousMediaItem,
            hasNext: viewModel.hasNextMediaItem
        )

        guard dir != 0 else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                videoPagingOffset = 0
            }
            return
        }

        let targetOffset = dir > 0
            ? -(canvasWidth + DevelopPagingPhysics.pageSpacing)
            : (canvasWidth + DevelopPagingPhysics.pageSpacing)
        isAnimatingVideoPageCommit = true

        withAnimation(.spring(response: 0.26, dampingFraction: 0.90), completionCriteria: .logicallyComplete) {
            videoPagingOffset = targetOffset
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                viewModel.navigateRelative(offset: dir)
                videoPagingOffset = 0
                isAnimatingVideoPageCommit = false
            }
        }
    }

    private var offlineOverlayCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(VeyoTheme.warningAmber)

            VStack(spacing: 6) {
                Text("外接储存已断开 / 媒体离线")
                    .font(.headline)
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text(viewModel.activeOfflineReason ?? "请重新连接 USB-C 读卡器，目前的调色参数、时间码与星级已完整保留。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        await viewModel.checkMediaAvailability(attemptAutoReconnect: true)
                    }
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)

                Button {
                    isPickingCompanionProxy = false
                    isRelinkingFolder = true
                    isImportingCubeLUT = false
                    isShowingFileImporter = true
                } label: {
                    Label("重新定位文件夹", systemImage: "folder.badge.questionmark")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(VeyoTheme.controlSurface)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VeyoTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}
