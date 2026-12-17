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
    @State private var isShowingPhotosPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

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
            Color(red: 0.043, green: 0.043, blue: 0.05)
                .ignoresSafeArea()
        }
        .overlay {
            if viewModel.isImporting || viewModel.isScanningFolder {
                ZStack {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.2)
                        Text(viewModel.isScanningFolder ? "正在扫描文件夹索引…" : "正在加载...")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }

            if let toast = viewModel.toastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.84), in: Capsule())
                        .overlay(Capsule().stroke(Color.green.opacity(0.65), lineWidth: 1))
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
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
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: isRelinkingFolder
                ? [.folder]
                : (isPickingCompanionProxy
                    ? [.movie, .mpeg4Movie, .quickTimeMovie]
                    : Self.importContentTypes),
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
                } else {
                    viewModel.importFromFilePicker(urls: urls)
                }
            case .failure(let error):
                viewModel.importErrorMessage = "文件选择失败：\(error.localizedDescription)"
            }
            isPickingCompanionProxy = false
            isRelinkingFolder = false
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
        VStack(spacing: 8) {
            TopBarInfoView(
                projectName: project.name,
                activeTab: Binding(
                    get: { viewModel.activeTab },
                    set: { viewModel.switchTab(to: $0) }
                ),
                itemCount: viewModel.mediaItems.count,
                canExport: viewModel.canExport,
                onBackToProjects: {
                    viewModel.closeActiveProject()
                },
                onImportFiles: {
                    isPickingCompanionProxy = false
                    isRelinkingFolder = false
                    isShowingFileImporter = true
                },
                onImportPhotos: {
                    isShowingPhotosPicker = true
                },
                onExport: {
                    viewModel.prepareExportSheet()
                }
            )
            .padding(.horizontal, 14)
            .padding(.top, 6)

            if viewModel.activeTab == .mediaBin {
                MediaBinView(
                    viewModel: viewModel,
                    onImportFolderOrFiles: {
                        isPickingCompanionProxy = false
                        isRelinkingFolder = false
                        isShowingFileImporter = true
                    },
                    onImportPhotos: {
                        isShowingPhotosPicker = true
                    },
                    onRelinkFolder: {
                        isPickingCompanionProxy = false
                        isRelinkingFolder = true
                        isShowingFileImporter = true
                    }
                )
            } else if viewModel.activeAssetType == .photo {
                PhotoDevelopView(viewModel: viewModel, offlineOverlay: AnyView(offlineOverlayCard))
            } else {
                developWorkspace
            }
        }
    }

    @ViewBuilder
    private var developWorkspace: some View {
        VStack(spacing: 8) {
            if let meta = viewModel.metadata {
                developClipHeader(meta: meta)
                    .padding(.horizontal, 14)
            }

            viewportArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)

            TimelineScrubberView(
                isPlaying: viewModel.isPlaying,
                canPlay: viewModel.hasPlayableVideo,
                currentTime: viewModel.currentTimeSeconds,
                duration: viewModel.durationSeconds,
                fps: viewModel.metadata?.nominalFrameRate ?? 24.0,
                onTogglePlay: { viewModel.togglePlayPause() },
                onScrubStart: { viewModel.beginScrubbing() },
                onScrubChange: { viewModel.scrub(to: $0) },
                onScrubEnd: { viewModel.endScrubbing(at: $0) }
            )
            .padding(.horizontal, 16)

            GradingControlsDeckView(
                grade: viewModel.grade,
                selectedParameter: $viewModel.selectedParameter,
                rating: viewModel.activeItemRating,
                isDrawerExpanded: viewModel.isDevelopDrawerExpanded,
                isEnabled: viewModel.hasPlayableVideo,
                hasSelectedItem: viewModel.selectedClipID != nil,
                onToggleDrawer: { expanded in
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        viewModel.setDevelopDrawerExpanded(expanded)
                    }
                },
                onSetRating: { viewModel.setActiveItemRating($0) },
                onSelectProfile: { viewModel.setInputProfile($0) },
                onChangeValue: { viewModel.updateSelectedParameterValue($0) },
                onResetSelected: { viewModel.resetSelectedParameter() },
                onResetAll: { viewModel.resetAllParameters() }
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }

    private func developClipHeader(meta: VideoClipMetadata) -> some View {
        HStack(spacing: 8) {
            Button {
                viewModel.switchTab(to: .mediaBin)
            } label: {
                Label("Media Bin", systemImage: "chevron.left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            Text(meta.filename)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if let posText = viewModel.currentMediaPositionText {
                Text(posText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            Text(viewModel.crmStatus?.metadata.compactBadgeText ?? meta.compactBadgeText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color(red: 0.96, green: 0.56, blue: 0.22))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var viewportArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black)

            if viewModel.activeClipAvailability == .missing {
                offlineOverlayCard
            } else if viewModel.hasPlayableVideo, let renderer = viewModel.renderer {
                MetalPreviewView(
                    renderer: renderer,
                    isBeforeAfterHeld: viewModel.isBeforeAfterHeld,
                    onBeforeAfterChanged: { held in
                        viewModel.setBeforeAfterHeld(held)
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if let crm = viewModel.crmStatus {
                CRMStatusCardView(
                    status: crm,
                    onLoadDetectedProxy: { proxyURL in
                        viewModel.loadDetectedCompanionProxy(proxyURL)
                    },
                    onPickCompanionProxy: {
                        isPickingCompanionProxy = true
                        isRelinkingFolder = false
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
                        .foregroundStyle(.white)
                    Button {
                        viewModel.switchTab(to: .mediaBin)
                    } label: {
                        Label("前往 Media Bin 选择或导入素材", systemImage: "rectangle.grid.2x2")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.92, green: 0.42, blue: 0.16))
                }
                .padding(24)
            }

            if let crm = viewModel.crmStatus, crm.activeProxyFilename != nil {
                VStack {
                    HStack {
                        Label("代理调色：\(crm.activeProxyFilename ?? "")", systemImage: "film.stack")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.68), in: Capsule())
                        Spacer()
                    }
                    .padding(12)
                    Spacer()
                }
            }

            if viewModel.hasPlayableVideo && viewModel.activeClipAvailability == .available {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            viewModel.enterFullscreenPreview()
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(.black.opacity(0.58), in: Circle())
                                .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("全屏预览")
                    }
                    .padding(10)
                }
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > 60 && abs(dx) > abs(dy) * 1.5 {
                        viewModel.navigateRelative(offset: dx < 0 ? 1 : -1)
                    }
                }
        )
    }

    private var offlineOverlayCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.red)

            VStack(spacing: 6) {
                Text("外接储存已断开 / 媒体离线")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(viewModel.activeOfflineReason ?? "请重新连接 USB-C 读卡器，目前的调色参数、时间码与星级已完整保留。")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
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
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.96, green: 0.56, blue: 0.22))

                Button {
                    isPickingCompanionProxy = false
                    isRelinkingFolder = true
                    isShowingFileImporter = true
                } label: {
                    Label("重新定位文件夹", systemImage: "folder.badge.questionmark")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.85))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
