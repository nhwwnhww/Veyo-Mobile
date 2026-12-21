import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore

/// Transferable video wrapper for extracting audio into the local Music Library.
private struct LibraryPickedVideoFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("veyo_lib_extract_\(UUID().uuidString).\(ext)")
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

/// Home screen "音乐素材库" tab for managing all local music assets, quick imports (Link / Files / Video),
/// category organization, favorites, and storage/cache cleanup.
struct MusicLibraryView: View {
    @Bindable var viewModel: DarkroomViewModel
    var showsEmbeddedHeader: Bool = true

    @State private var searchText: String = ""
    @State private var selectedFilter: String = "全部"
    @State private var isShowingLinkImportSheet: Bool = false
    @State private var isShowingFileImporter: Bool = false
    @State private var pickedVideoItem: PhotosPickerItem? = nil
    @State private var editingItem: LocalMusicLibraryItem? = nil
    @State private var deletingItem: LocalMusicLibraryItem? = nil
    @State private var isShowingCleanupUnusedConfirm: Bool = false
    @State private var isShowingNewCategoryAlert: Bool = false
    @State private var newCategoryName: String = ""
    @State private var inUsePaths: Set<String> = []

    private var filterPills: [String] {
        ["全部", "收藏"] + viewModel.musicLibrary.allCategories
    }

    private var filteredItems: [LocalMusicLibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return viewModel.musicLibrary.items.filter { item in
            let matchesCategory: Bool
            switch selectedFilter {
            case "全部":
                matchesCategory = true
            case "收藏":
                matchesCategory = item.isFavorite
            default:
                matchesCategory = item.category == selectedFilter
            }
            guard matchesCategory else { return false }
            if query.isEmpty { return true }
            return item.title.lowercased().contains(query)
                || item.category.lowercased().contains(query)
                || (item.artist?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsEmbeddedHeader {
                headerSection
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
            }

            ScrollView {
                VStack(spacing: 14) {
                    quickImportStrip
                        .padding(.horizontal, 18)

                    storageAndCacheCard
                        .padding(.horizontal, 18)

                    if !viewModel.workspaceMusicCatalogTracks.isEmpty {
                        cloudMusicSection
                    }

                    if let err = viewModel.workspaceMusicErrorMessage {
                        errorBanner(err)
                            .padding(.horizontal, 18)
                    }

                    searchAndCategoryBar

                    if viewModel.isImportingWorkspaceAudio {
                        HStack(spacing: 10) {
                            ProgressView().tint(VeyoTheme.accent)
                            Text("正在导入音频并生成波形…")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(VeyoTheme.textPrimary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 18)
                    }

                    if filteredItems.isEmpty {
                        emptyLibraryCard
                            .padding(.horizontal, 18)
                            .padding(.top, 12)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(filteredItems) { item in
                                libraryTrackRow(item)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
                .padding(.bottom, 28)
            }
        }
        .background(VeyoTheme.canvas)
        .onAppear {
            viewModel.musicLibrary.refreshStorageStats()
            inUsePaths = viewModel.inUseMusicRelativePathsAcrossAllProjects()
        }
        .onDisappear {
            viewModel.workspaceAudioPlayback.stopPreview()
        }
        .sheet(isPresented: $isShowingLinkImportSheet) {
            MusicLinkImportSheet(
                viewModel: viewModel,
                addToWorkspace: false
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingItem) { item in
            MusicItemMetadataSheet(
                item: item,
                categories: viewModel.musicLibrary.allCategories
            ) { newTitle, newCategory in
                viewModel.musicLibrary.updateMetadata(id: item.id, title: newTitle, category: newCategory)
            }
            .presentationDetents([.height(340)])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    let targetCategory = (selectedFilter != "全部" && selectedFilter != "收藏") ? selectedFilter : nil
                    viewModel.importLocalAudioFileToWorkspace(url: url, addToWorkspace: false, category: targetCategory)
                }
            case .failure(let error):
                viewModel.workspaceMusicErrorMessage = error.localizedDescription
            }
        }
        .onChange(of: pickedVideoItem) { _, newItem in
            guard let newItem else { return }
            let targetCategory = (selectedFilter != "全部" && selectedFilter != "收藏") ? selectedFilter : nil
            Task { @MainActor in
                defer { pickedVideoItem = nil }
                viewModel.isImportingWorkspaceAudio = true
                do {
                    if let picked = try await newItem.loadTransferable(type: LibraryPickedVideoFile.self) {
                        viewModel.extractVideoAudioToWorkspace(
                            videoURL: picked.url,
                            title: "视频提取音频",
                            addToWorkspace: false,
                            category: targetCategory
                        )
                    } else {
                        viewModel.isImportingWorkspaceAudio = false
                        viewModel.workspaceMusicErrorMessage = "无法读取所选视频文件。"
                    }
                } catch {
                    viewModel.isImportingWorkspaceAudio = false
                    viewModel.workspaceMusicErrorMessage = "读取相册视频失败：\(error.localizedDescription)"
                }
            }
        }
        .alert("删除音乐", isPresented: Binding(
            get: { deletingItem != nil },
            set: { if !$0 { deletingItem = nil } }
        )) {
            Button("取消", role: .cancel) { deletingItem = nil }
            Button("确认删除", role: .destructive) {
                if let item = deletingItem {
                    if viewModel.workspaceAudioPlayback.previewingTrackID == item.id.uuidString {
                        viewModel.workspaceAudioPlayback.stopPreview()
                    }
                    viewModel.musicLibrary.deleteItem(id: item.id)
                    inUsePaths = viewModel.inUseMusicRelativePathsAcrossAllProjects()
                }
                deletingItem = nil
            }
        } message: {
            if let item = deletingItem {
                if inUsePaths.contains(item.localRelativePath) {
                    Text("「\(item.title)」当前正在被某个视频工程的时间线使用。删除后对应工程将无法播放该背景音乐，确定删除吗？")
                } else {
                    Text("确定从本地音乐库永久删除「\(item.title)」吗？")
                }
            }
        }
        .alert("清理未使用音乐", isPresented: $isShowingCleanupUnusedConfirm) {
            Button("取消", role: .cancel) {}
            Button("开始清理", role: .destructive) {
                viewModel.cleanupUnusedLocalMusic()
                inUsePaths = viewModel.inUseMusicRelativePathsAcrossAllProjects()
            }
        } message: {
            Text("将删除所有未被任何视频工程时间线引用的本地音频文件，正在使用的音乐会自动保留。")
        }
        .alert("新建音乐分类", isPresented: $isShowingNewCategoryAlert) {
            TextField("例如：日落、人像、旅拍", text: $newCategoryName)
            Button("取消", role: .cancel) { newCategoryName = "" }
            Button("创建") {
                let trimmed = newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    viewModel.musicLibrary.addCustomCategory(trimmed)
                    selectedFilter = trimmed
                }
                newCategoryName = ""
            }
        }
    }

    // MARK: - Subviews

    private var headerSection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("音乐素材库")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("共 \(viewModel.musicLibrary.items.count) 首本地音乐 · 跨工程通用")
                    .font(.system(size: 12))
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            Spacer()
            Button {
                isShowingLinkImportSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "link.badge.plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("快速导入")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(VeyoTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var quickImportStrip: some View {
        HStack(spacing: 10) {
            Button {
                isShowingLinkImportSheet = true
            } label: {
                MusicQuickImportCard(
                    icon: "link",
                    title: "粘贴链接",
                    subtitle: "Flow / Drive"
                )
            }
            .buttonStyle(.plain)

            Button {
                isShowingFileImporter = true
            } label: {
                MusicQuickImportCard(
                    icon: "folder.badge.plus",
                    title: "本地文件",
                    subtitle: "MP3 / M4A / WAV"
                )
            }
            .buttonStyle(.plain)

            PhotosPicker(
                selection: $pickedVideoItem,
                matching: .videos,
                photoLibrary: .shared()
            ) {
                MusicQuickImportCard(
                    icon: "waveform.badge.plus",
                    title: "视频提取",
                    subtitle: "相册分离音轨"
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var storageAndCacheCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.teal)
                    Text("本地曲库 \(LocalMusicLibraryStore.formatByteSize(viewModel.musicLibrary.libraryDiskBytes))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                Text("云端试听缓存 \(LocalMusicLibraryStore.formatByteSize(viewModel.musicLibrary.cloudCacheDiskBytes))")
                    .font(.system(size: 11))
                    .foregroundStyle(VeyoTheme.textSecondary)
            }

            Spacer()

            Button {
                viewModel.clearMusicCloudCache()
            } label: {
                Text("清缓存")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                isShowingCleanupUnusedConfirm = true
            } label: {
                Text("清未使用")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var cloudMusicSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Google Drive 云端音乐（\(viewModel.workspaceMusicCatalogTracks.count)）", systemImage: "icloud")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.teal)
                Spacer()
            }
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(viewModel.workspaceMusicCatalogTracks) { entry in
                        let isPreviewing = viewModel.workspaceAudioPlayback.previewingTrackID == entry.id
                        let isBusy = viewModel.downloadingMusicTrackID == entry.id
                        let isInLibrary = viewModel.musicLibrary.items.contains { $0.remoteCatalogID == entry.id }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Button {
                                    viewModel.togglePreviewCatalogTrack(entry)
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(isPreviewing ? Color.teal : Color.white.opacity(0.12))
                                            .frame(width: 30, height: 30)
                                        if isBusy {
                                            ProgressView().scaleEffect(0.65).tint(.white)
                                        } else {
                                            Image(systemName: isPreviewing ? "pause.fill" : "play.fill")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(isPreviewing ? .black : .white)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .lineLimit(1)
                                    Text(entry.category ?? entry.sourceTag ?? "云端")
                                        .font(.system(size: 10))
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                        .lineLimit(1)
                                }
                            }

                            HStack {
                                if let dur = entry.durationSeconds {
                                    Text(formatDuration(dur))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(VeyoTheme.textMuted)
                                }
                                Spacer()
                                if isInLibrary {
                                    Text("已入库")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.teal)
                                } else {
                                    Button {
                                        viewModel.downloadCloudMusicToLibrary(entry)
                                    } label: {
                                        Text("下载入库")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(Color.white, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isBusy)
                                }
                            }
                        }
                        .padding(10)
                        .frame(width: 170)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(VeyoTheme.border, lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var searchAndCategoryBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(VeyoTheme.textMuted)
                TextField("搜索歌名或分类…", text: $searchText)
                    .font(.system(size: 13))
                    .foregroundStyle(VeyoTheme.textPrimary)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(VeyoTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(filterPills, id: \.self) { pill in
                        let isSelected = selectedFilter == pill
                        Button {
                            selectedFilter = pill
                        } label: {
                            HStack(spacing: 4) {
                                if pill == "收藏" {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10))
                                }
                                Text(pill)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            }
                            .foregroundStyle(isSelected ? Color.black : VeyoTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? Color.white : VeyoTheme.surface)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        isShowingNewCategoryAlert = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("分类")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.teal)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.teal.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func libraryTrackRow(_ item: LocalMusicLibraryItem) -> some View {
        let isPreviewing = viewModel.workspaceAudioPlayback.previewingTrackID == item.id.uuidString
        let isInUse = inUsePaths.contains(item.localRelativePath)

        return HStack(spacing: 12) {
            Button {
                viewModel.togglePreviewLibraryItem(item)
            } label: {
                ZStack {
                    Circle()
                        .fill(isPreviewing ? Color.teal : Color.white.opacity(0.1))
                        .frame(width: 40, height: 40)
                    Image(systemName: isPreviewing ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isPreviewing ? .black : .white)
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)

                    if isInUse {
                        Text("使用中")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(VeyoTheme.accent.opacity(0.16), in: Capsule())
                    }
                }

                HStack(spacing: 6) {
                    Text(item.category)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.teal)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.teal.opacity(0.14), in: Capsule())

                    Text(item.sourceKind.displayBadge)
                    Text("·")
                    Text(formatDuration(item.durationSeconds))
                        .monospacedDigit()
                    if item.fileSizeBytes > 0 {
                        Text("·")
                        Text(LocalMusicLibraryStore.formatByteSize(item.fileSizeBytes))
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(VeyoTheme.textSecondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                viewModel.musicLibrary.toggleFavorite(id: item.id)
            } label: {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(item.isFavorite ? Color.yellow : VeyoTheme.textMuted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    editingItem = item
                } label: {
                    Label("重命名 / 修改分类", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deletingItem = item
                } label: {
                    Label("从本地曲库删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(width: 28, height: 30)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(isPreviewing ? Color.teal.opacity(0.6) : VeyoTheme.border, lineWidth: 1)
        )
    }

    private var emptyLibraryCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.house")
                .font(.system(size: 34))
                .foregroundStyle(VeyoTheme.textMuted)
            Text(viewModel.musicLibrary.items.isEmpty ? "本地音乐库还是空的" : "当前筛选下没有音乐")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("支持从 Google Flow Music 下载后通过系统分享直达微影，或点上方「粘贴链接 / 本地文件 / 视频提取」快速入库。")
                .font(.system(size: 12))
                .foregroundStyle(VeyoTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                viewModel.workspaceMusicErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// Reusable sheet for importing a single music track via Google Flow Music / Google Drive / Direct Audio URL.
struct MusicLinkImportSheet: View {
    @Bindable var viewModel: DarkroomViewModel
    let addToWorkspace: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var urlInput: String = ""
    @State private var customTitle: String = ""
    @State private var selectedCategory: String = "Flow AI"

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("音频或分享链接")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("粘贴 Flow Music / Google Drive 链接或直链", text: $urlInput)
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("自定义曲名（可选）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("留空则自动识别文件名或页面标题", text: $customTitle)
                        .font(.system(size: 13))
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("归类到")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(viewModel.musicLibrary.allCategories, id: \.self) { cat in
                                let active = selectedCategory == cat
                                Button {
                                    selectedCategory = cat
                                } label: {
                                    Text(cat)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? .black : .white.opacity(0.8))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(active ? Color.teal : Color.white.opacity(0.1), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Text("提示：Google Flow Music 若设为私密链接，可先在 Flow Music 点「… → Download (M4A/MP3)」，再用系统分享直接发送到微影。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    let link = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !link.isEmpty else { return }
                    viewModel.importMusicFromLink(
                        link,
                        customTitle: customTitle,
                        category: selectedCategory,
                        addToWorkspace: addToWorkspace
                    )
                    dismiss()
                } label: {
                    Text(addToWorkspace ? "下载并加入时间线" : "下载并存入本地曲库")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? Color.white.opacity(0.25)
                            : Color.teal,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(18)
            .background(Color(white: 0.08).ignoresSafeArea())
            .navigationTitle("粘贴链接导入音乐")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Compact sheet for renaming a local library track or changing its category tag.
private struct MusicItemMetadataSheet: View {
    let item: LocalMusicLibraryItem
    let categories: [String]
    let onSave: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var category: String

    init(
        item: LocalMusicLibraryItem,
        categories: [String],
        onSave: @escaping (String, String) -> Void
    ) {
        self.item = item
        self.categories = categories
        self.onSave = onSave
        self._title = State(initialValue: item.title)
        self._category = State(initialValue: item.category)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("曲目名称")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("输入名称", text: $title)
                        .font(.system(size: 14))
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("所属分类")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("输入或点选下方分类", text: $category)
                        .font(.system(size: 14))
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(categories, id: \.self) { cat in
                                let active = category == cat
                                Button {
                                    category = cat
                                } label: {
                                    Text(cat)
                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? .black : .white.opacity(0.8))
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(active ? Color.teal : Color.white.opacity(0.1), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                Spacer()
            }
            .padding(18)
            .background(Color(white: 0.08).ignoresSafeArea())
            .navigationTitle("整理曲目信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(title, category)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct MusicQuickImportCard: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.teal)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(VeyoTheme.textMuted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}
