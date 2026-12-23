import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore

/// Transferable movie wrapper for extracting audio from a video picked via `PhotosPicker`.
private struct PickedVideoFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("veyo_extract_\(UUID().uuidString).\(ext)")
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

/// Music picker sheet supporting Unified Local Music Library, Single-Track Link Import,
/// Public Google Drive Catalog (`catalog.json`), Photos video audio extraction, and local Files import.
public struct WorkspaceMusicSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss

    private enum MusicTab: String, CaseIterable, Identifiable {
        case library = "我的曲库"
        case link = "链接导入"
        case cloud = "云端曲库"
        case extract = "视频提取"
        case files = "本地文件"

        var id: String { rawValue }
    }

    @State private var activeTab: MusicTab = .library
    @State private var libraryCategoryFilter: String = "全部"
    @State private var singleLinkURL: String = ""
    @State private var singleLinkTitle: String = ""
    @State private var singleLinkCategory: String = "Flow AI"
    @State private var catalogInput: String = ""
    @State private var isEditingCatalogURL: Bool = false
    @State private var selectedCategory: String = "全部"
    @State private var isShowingAudioFileImporter: Bool = false
    @State private var pickedVideoItem: PhotosPickerItem? = nil

    public init(viewModel: DarkroomViewModel) {
        self.viewModel = viewModel
    }

    private var libraryFilterPills: [String] {
        ["全部", "收藏"] + viewModel.musicLibrary.allCategories
    }

    private var filteredLibraryItems: [LocalMusicLibraryItem] {
        viewModel.musicLibrary.items.filter { item in
            switch libraryCategoryFilter {
            case "全部": return true
            case "收藏": return item.isFavorite
            default: return item.category == libraryCategoryFilter
            }
        }
    }

    private var availableCategories: [String] {
        var seen = Set<String>()
        var result = ["全部"]
        for track in viewModel.workspaceMusicCatalogTracks {
            if let cat = track.category?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cat.isEmpty,
               !seen.contains(cat) {
                seen.insert(cat)
                result.append(cat)
            }
        }
        return result
    }

    private var filteredTracks: [WorkspaceMusicCatalogEntry] {
        guard selectedCategory != "全部" else {
            return viewModel.workspaceMusicCatalogTracks
        }
        return viewModel.workspaceMusicCatalogTracks.filter {
            $0.category?.trimmingCharacters(in: .whitespacesAndNewlines) == selectedCategory
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(MusicTab.allCases) { tab in
                            let isSelected = activeTab == tab
                            Button {
                                activeTab = tab
                            } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.78))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? Color.white : Color.white.opacity(0.1))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.top, 10)
                .padding(.bottom, 12)

                if let err = viewModel.workspaceMusicErrorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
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
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }

                Group {
                    switch activeTab {
                    case .library:
                        localLibraryTab
                    case .link:
                        singleLinkImportTab
                    case .cloud:
                        cloudCatalogTab
                    case .extract:
                        extractVideoTab
                    case .files:
                        localFilesTab
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(white: 0.08).ignoresSafeArea())
            .navigationTitle(viewModel.isReplacingWorkspaceAudioClip ? "替换背景音乐" : "添加音乐")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        viewModel.workspaceAudioPlayback.stopPreview()
                        dismiss()
                    }
                    .foregroundStyle(.white.opacity(0.85))
                }
                if activeTab == .cloud && !viewModel.workspaceMusicCatalogURL.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            viewModel.refreshWorkspaceMusicCatalog()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .disabled(viewModel.isLoadingWorkspaceMusicCatalog)
                    }
                }
            }
            .onAppear {
                catalogInput = viewModel.workspaceMusicCatalogURL
                isEditingCatalogURL = viewModel.workspaceMusicCatalogURL.isEmpty
                if viewModel.musicLibrary.items.isEmpty && !viewModel.workspaceMusicCatalogURL.isEmpty {
                    activeTab = .cloud
                }
            }
            .onDisappear {
                viewModel.workspaceAudioPlayback.stopPreview()
            }
            .fileImporter(
                isPresented: $isShowingAudioFileImporter,
                allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.importLocalAudioFileToWorkspace(url: url, addToWorkspace: true)
                    }
                case .failure(let error):
                    viewModel.workspaceMusicErrorMessage = error.localizedDescription
                }
            }
            .onChange(of: pickedVideoItem) { _, newItem in
                guard let newItem else { return }
                Task { @MainActor in
                    defer { pickedVideoItem = nil }
                    viewModel.isImportingWorkspaceAudio = true
                    do {
                        if let picked = try await newItem.loadTransferable(type: PickedVideoFile.self) {
                            viewModel.extractVideoAudioToWorkspace(
                                videoURL: picked.url,
                                title: "视频提取音频",
                                addToWorkspace: true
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
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Tab 1: Unified Local Music Library

    private var localLibraryTab: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(libraryFilterPills, id: \.self) { pill in
                        let isSelected = libraryCategoryFilter == pill
                        Button {
                            libraryCategoryFilter = pill
                        } label: {
                            Text(pill)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.78))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isSelected ? Color.teal : Color.white.opacity(0.1))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            if filteredLibraryItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.house")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.28))
                    Text(viewModel.musicLibrary.items.isEmpty ? "本地音乐库暂无曲目" : "当前分类下暂无曲目")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("可在 App 主页「音乐库」提前整理收藏，或切换上方「链接导入 / 云端曲库 / 视频提取 / 本地文件」直接导入。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredLibraryItems) { item in
                            localLibraryRow(item)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private func localLibraryRow(_ item: LocalMusicLibraryItem) -> some View {
        let isPreviewing = viewModel.workspaceAudioPlayback.previewingTrackID == item.id.uuidString

        return HStack(spacing: 12) {
            Button {
                viewModel.togglePreviewLibraryItem(item)
            } label: {
                ZStack {
                    Circle()
                        .fill(isPreviewing ? Color.teal : Color.white.opacity(0.12))
                        .frame(width: 38, height: 38)
                    Image(systemName: isPreviewing ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isPreviewing ? .black : .white)
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if item.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.yellow)
                    }
                }
                HStack(spacing: 6) {
                    Text(item.category)
                        .foregroundStyle(.teal)
                    Text("·")
                    Text(item.sourceKind.displayBadge)
                    Text("·")
                    Text(formatDuration(item.durationSeconds))
                        .monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                viewModel.useLibraryMusicTrackInWorkspace(item)
            } label: {
                Text("使用")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Tab 2: Single-Track Link Import (Flow Music / Drive / Direct URL)

    private var singleLinkImportTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("粘贴音乐链接")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("Google Flow Music / Drive 分享链接或直链", text: $singleLinkURL)
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(11)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("曲名（可选）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("留空自动识别", text: $singleLinkTitle)
                        .font(.system(size: 13))
                        .padding(11)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("自动归类到")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(viewModel.musicLibrary.allCategories, id: \.self) { cat in
                                let active = singleLinkCategory == cat
                                Button {
                                    singleLinkCategory = cat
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

                Text("导入后会自动保存到「我的曲库」，下次在其他工程可直接复用。若 Flow Music 曲目为私密链接，可在 Flow Music 点击「… → Download (M4A/MP3)」后通过系统分享直接发送到微影。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                if viewModel.isImportingWorkspaceAudio {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("正在下载并生成波形…")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                } else {
                    Button {
                        let trimmed = singleLinkURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        viewModel.importMusicFromLink(
                            trimmed,
                            customTitle: singleLinkTitle,
                            category: singleLinkCategory,
                            addToWorkspace: true
                        )
                    } label: {
                        Text("下载入库并加入时间线")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                singleLinkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.white.opacity(0.25)
                                : Color.teal,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(singleLinkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
    }

    // MARK: - Tab 3: Google Drive Public Catalog

    private var cloudCatalogTab: some View {
        VStack(spacing: 10) {
            catalogConfigCard
                .padding(.horizontal, 16)

            if availableCategories.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(availableCategories, id: \.self) { category in
                            let isSelected = selectedCategory == category
                            Button {
                                selectedCategory = category
                            } label: {
                                Text(category)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.8))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? Color.white : Color.white.opacity(0.1))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            if viewModel.isLoadingWorkspaceMusicCatalog {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("正在从 Google Drive 拉取曲库清单…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredTracks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.28))
                    Text(viewModel.workspaceMusicCatalogURL.isEmpty
                         ? "绑定你的 Google Drive 公共曲库"
                         : "曲库中暂无曲目")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("在上方粘贴 Google Drive 中 catalog.json 的公开分享链接（或文件 ID），即可直接试听并下载你存放的音乐或 Google Flow Music 曲目。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredTracks) { entry in
                            catalogTrackRow(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    private var catalogConfigCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.badge.icloud")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.teal)
                Text(viewModel.workspaceMusicCatalogName ?? "Google Drive 公共曲库")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Button(isEditingCatalogURL ? "收起" : "配置链接") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isEditingCatalogURL.toggle()
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.teal)
            }

            if isEditingCatalogURL {
                HStack(spacing: 8) {
                    TextField("粘贴 catalog.json 分享链接或 Drive 文件 ID", text: $catalogInput)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    Button("连接") {
                        viewModel.saveAndFetchWorkspaceMusicCatalog(urlString: catalogInput)
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if !catalogInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                isEditingCatalogURL = false
                            }
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.teal, in: RoundedRectangle(cornerRadius: 8))
                }

                Text("提示：将音频文件与 catalog.json 放在同一 Google Drive 公开文件夹（设为「知道链接的任何人可查看」），即可免登录高速同步。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private func catalogTrackRow(_ entry: WorkspaceMusicCatalogEntry) -> some View {
        let isPreviewing = viewModel.workspaceAudioPlayback.previewingTrackID == entry.id
        let isBusy = viewModel.downloadingMusicTrackID == entry.id
        let isCached = WorkspaceMusicStorage.cachedURLIfPresent(for: entry) != nil

        return HStack(spacing: 12) {
            Button {
                viewModel.togglePreviewCatalogTrack(entry)
            } label: {
                ZStack {
                    Circle()
                        .fill(isPreviewing ? Color.teal : Color.white.opacity(0.12))
                        .frame(width: 38, height: 38)
                    if isBusy {
                        ProgressView()
                            .scaleEffect(0.75)
                            .tint(.white)
                    } else {
                        Image(systemName: isPreviewing ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isPreviewing ? .black : .white)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isBusy)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if let tag = entry.sourceTag, !tag.isEmpty {
                        Text(tag)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.teal.opacity(0.16), in: Capsule())
                    }
                }

                HStack(spacing: 6) {
                    if let artist = entry.artist, !artist.isEmpty {
                        Text(artist)
                    }
                    if let dur = entry.durationSeconds {
                        Text(formatDuration(dur))
                            .monospacedDigit()
                    }
                    if let bpm = entry.bpm {
                        Text("\(bpm) BPM")
                    }
                    if isCached {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.teal.opacity(0.85))
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                viewModel.addCatalogMusicTrack(entry)
            } label: {
                Text("使用")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Tab 4: Extract Audio from Photos Video

    private var extractVideoTab: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(.teal)

            Text("从相册视频提取背景音乐")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)

            Text("选择一段包含配乐或现场声的视频，微影会自动无损分离出 M4A 音轨并同时保存到本地音乐库。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            if viewModel.isImportingWorkspaceAudio {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("正在提取音轨…")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.top, 6)
            } else {
                PhotosPicker(
                    selection: $pickedVideoItem,
                    matching: .videos,
                    photoLibrary: .shared()
                ) {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle.angled")
                        Text("选择相册视频")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Color.white, in: Capsule())
                }
                .padding(.top, 4)
            }

            Spacer()
        }
    }

    // MARK: - Tab 5: Local Files Import

    private var localFilesTab: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(.teal)

            Text("从「文件」导入音频")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)

            Text("支持 MP3、M4A、WAV、AIFF 格式；导入后会自动存入「我的曲库」，方便跨工程随时复用。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            if viewModel.isImportingWorkspaceAudio {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("正在导入并生成波形…")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.top, 6)
            } else {
                Button {
                    isShowingAudioFileImporter = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.badge.plus")
                        Text("打开「文件」选择音乐")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }

            Spacer()
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Adaptive Audio Beat-Sync Control Sheet

public struct WorkspaceBeatSyncSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draftConfig: WorkspaceBeatSyncConfig = .default
    @State private var entrySeconds: Double = 0
    @State private var previewPlayer: AVPlayer? = nil
    @State private var isAuditioningEntry: Bool = false

    public init(viewModel: DarkroomViewModel) {
        self.viewModel = viewModel
    }

    private var audioClip: WorkspaceAudioClip? {
        viewModel.activeBeatSyncAudioClip
    }

    private var previewCutOffsets: [Double] {
        guard let clip = audioClip, let analysis = clip.beatAnalysis else { return [] }
        let window = max(1.0, clip.sourceTotalDurationSeconds - entrySeconds)
        return analysis.selectedCutOffsets(entrySeconds: entrySeconds, maxWindowSeconds: window, config: draftConfig)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let clip = audioClip {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 14) {
                            trackSummaryCard(clip: clip)

                            if viewModel.isAnalyzingWorkspaceBeats {
                                analyzingCard
                            } else if let analysis = clip.beatAnalysis {
                                waveformAndEntryCard(clip: clip, analysis: analysis)
                                strategySelectorCard(analysis: analysis)
                                fineTuneCard
                            } else {
                                Button {
                                    viewModel.analyzeBeatsForActiveAudio(force: true)
                                } label: {
                                    Label("开始本地节拍与高潮识别", systemImage: "waveform.badge.magnifyingglass")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.onAccent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 20)
                    }

                    stickyApplyFooter(clip: clip)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 34))
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text("当前时间线还没有背景音乐")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Button {
                            dismiss()
                            viewModel.openWorkspaceMusicPicker(replacing: false)
                        } label: {
                            Text("去添加背景音乐")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.onAccent)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(VeyoTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("音乐节拍卡点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        stopAudition()
                        dismiss()
                    }
                    .foregroundStyle(VeyoTheme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        stopAudition()
                        viewModel.analyzeBeatsForActiveAudio(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .disabled(viewModel.isAnalyzingWorkspaceBeats || audioClip == nil)
                }
            }
            .onAppear {
                draftConfig = viewModel.workspaceBeatSyncConfig
                entrySeconds = audioClip?.sourceStartSeconds ?? 0
                if let clip = audioClip, clip.beatAnalysis == nil {
                    viewModel.analyzeBeatsForActiveAudio(force: false)
                }
            }
            .onDisappear {
                stopAudition()
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Track Summary Card

    private func trackSummaryCard(clip: WorkspaceAudioClip) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(VeyoTheme.accent.opacity(0.16))
                    .frame(width: 40, height: 40)
                Image(systemName: "metronome")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(VeyoTheme.accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(clip.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)
                if let analysis = clip.beatAnalysis {
                    HStack(spacing: 6) {
                        Text("\(Int(analysis.bpm.rounded())) BPM")
                            .foregroundStyle(VeyoTheme.accent)
                        Text("·")
                        Text("\(analysis.beatCount) 节拍")
                        Text("·")
                        Text("\(analysis.peakCount) 高潮点")
                            .foregroundStyle(VeyoTheme.warningAmber)
                    }
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                } else {
                    Text("Apple vDSP 本地离线识别 · 零上传")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            Spacer(minLength: 4)

            Button {
                toggleAudition(clip: clip)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isAuditioningEntry ? "stop.fill" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(isAuditioningEntry ? "停止" : "试听进曲")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(isAuditioningEntry ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isAuditioningEntry ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private var analyzingCard: some View {
        VStack(spacing: 10) {
            ProgressView()
                .tint(VeyoTheme.accent)
            Text("正在本地分析鼓点节奏与高潮爆发点…")
                .font(.caption.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - Waveform + Adjustable Entry Point

    private func waveformAndEntryCard(clip: WorkspaceAudioClip, analysis: WorkspaceAudioBeatAnalysis) -> some View {
        let totalDur = max(1.0, clip.sourceTotalDurationSeconds)
        let activeCutTimes = Set(previewCutOffsets.prefix(max(1, viewModel.workspaceTimeline.clips.count)).map { Int(($0 + entrySeconds) * 10) })

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("进曲起点")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                Spacer()
                Text(formatTimecode(entrySeconds))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(VeyoTheme.accent)
            }

            // Visual waveform + beat/peak markers + entry playhead
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = geo.size.height
                let entryX = CGFloat(min(1, max(0, entrySeconds / totalDur))) * w
                let peaks = clip.waveformPeaks.isEmpty ? [Float](repeating: 0.4, count: 64) : clip.waveformPeaks

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VeyoTheme.canvas)

                    // Dim region before entry point
                    Rectangle()
                        .fill(Color.black.opacity(0.45))
                        .frame(width: entryX, height: h)

                    // Waveform bars
                    HStack(alignment: .center, spacing: 2) {
                        ForEach(0..<peaks.count, id: \.self) { i in
                            let level = CGFloat(max(0.12, min(1.0, peaks[i])))
                            Capsule(style: .continuous)
                                .fill(Color.teal.opacity(0.55))
                                .frame(maxWidth: .infinity)
                                .frame(height: max(4, level * (h - 14)))
                        }
                    }
                    .padding(.horizontal, 4)

                    // Beat & climax pins
                    ForEach(analysis.markers.filter(\.isEnabled)) { marker in
                        let frac = min(1, max(0, marker.timeSeconds / totalDur))
                        let x = CGFloat(frac) * w
                        let isChosenCut = activeCutTimes.contains(Int(marker.timeSeconds * 10))
                        if marker.kind == .peak {
                            Rectangle()
                                .fill(VeyoTheme.warningAmber.opacity(isChosenCut ? 0.95 : 0.45))
                                .frame(width: isChosenCut ? 2 : 1, height: h - 6)
                                .offset(x: x)
                        } else if marker.kind == .downbeat {
                            Rectangle()
                                .fill(VeyoTheme.accent.opacity(isChosenCut ? 0.95 : 0.32))
                                .frame(width: isChosenCut ? 1.8 : 1, height: isChosenCut ? h - 10 : 12)
                                .offset(x: x)
                        }
                    }

                    // Draggable entry line
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: h)
                        .offset(x: entryX)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(max(0, value.location.x / w), 1)
                            let next = Double(frac) * max(0, totalDur - 1.0)
                            entrySeconds = next
                            viewModel.setBeatSyncAudioEntryPoint(next)
                        }
                )
            }
            .frame(height: 62)

            Slider(
                value: Binding(
                    get: { entrySeconds },
                    set: { val in
                        entrySeconds = val
                        viewModel.setBeatSyncAudioEntryPoint(val)
                    }
                ),
                in: 0...max(0.5, totalDur - 1.0)
            )
            .tint(VeyoTheme.accent)

            // Smart recommended entry chips
            if !analysis.recommendedEntries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(analysis.recommendedEntries) { suggestion in
                            let active = abs(entrySeconds - suggestion.timeSeconds) < 0.25
                            Button {
                                entrySeconds = suggestion.timeSeconds
                                viewModel.setBeatSyncAudioEntryPoint(suggestion.timeSeconds)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                HStack(spacing: 4) {
                                    Text(suggestion.label)
                                    Text(formatTimecode(suggestion.timeSeconds))
                                        .monospacedDigit()
                                        .opacity(0.75)
                                }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(active ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - Adaptive Strategy Selector

    private func strategySelectorCard(analysis: WorkspaceAudioBeatAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("卡点策略（不必全卡，按节奏自定义）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(WorkspaceBeatSyncMode.allCases) { mode in
                    let active = draftConfig.mode == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            draftConfig.mode = mode
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(mode.displayName)
                                    .font(.caption.weight(.bold))
                            }
                            Text(mode.subtitle)
                                .font(.system(size: 10))
                                .opacity(active ? 0.9 : 0.7)
                                .lineLimit(2)
                        }
                        .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            active ? VeyoTheme.accent : VeyoTheme.controlSurface,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Context-specific adjustable parameters
            if draftConfig.mode == .everyNBeats {
                HStack {
                    Text("切镜频率")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                    HStack(spacing: 6) {
                        ForEach([1, 2, 4, 8], id: \.self) { step in
                            let active = draftConfig.beatStep == step
                            Button {
                                draftConfig.beatStep = step
                                UISelectionFeedbackGenerator().selectionChanged()
                            } label: {
                                Text("每 \(step) 拍")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(active ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if draftConfig.mode == .peakDrops {
                VStack(spacing: 10) {
                    HStack {
                        Text("高潮间隔")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach([1, 2, 3], id: \.self) { step in
                                let active = draftConfig.peakStep == step
                                Button {
                                    draftConfig.peakStep = step
                                    UISelectionFeedbackGenerator().selectionChanged()
                                } label: {
                                    Text(step == 1 ? "每次高潮" : "每 \(step) 个高潮")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(active ? VeyoTheme.warningAmber : VeyoTheme.controlSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(spacing: 4) {
                        HStack {
                            Text("高潮灵敏度")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            Text("\(Int(round(draftConfig.peakSensitivity * 100)))%")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(VeyoTheme.warningAmber)
                        }
                        Slider(value: $draftConfig.peakSensitivity, in: 0.25...0.90, step: 0.05)
                            .tint(VeyoTheme.warningAmber)
                    }
                }
            }
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - Fine-Tune Guardrails

    private var fineTuneCard: some View {
        VStack(spacing: 10) {
            VStack(spacing: 4) {
                HStack {
                    Text("视觉提前量（抵消人眼延迟）")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                    Text(String(format: "%+.0f ms", draftConfig.visualOffsetMs))
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(VeyoTheme.accent)
                }
                Slider(value: $draftConfig.visualOffsetMs, in: -80...80, step: 5)
                    .tint(VeyoTheme.accent)
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("片段偏短时自动微调慢放")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("最低 0.65x 弹性贴合节拍，避免出现黑帧")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $draftConfig.allowAutoSpeedFit)
                    .labelsHidden()
                    .tint(VeyoTheme.accent)
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("高潮切点自动加转场")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("切点落在大鼓点/高潮爆发处时自动叠加冲击转场")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: $draftConfig.autoClimaxTransition)
                        .labelsHidden()
                        .tint(VeyoTheme.accent)
                }

                if draftConfig.autoClimaxTransition {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(WorkspaceBeatSyncConfig.climaxTransitionChoices, id: \.id) { choice in
                                let active = draftConfig.climaxTransitionEffectID == choice.id
                                Button {
                                    draftConfig.climaxTransitionEffectID = choice.id
                                    UISelectionFeedbackGenerator().selectionChanged()
                                } label: {
                                    Text(choice.name)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(active ? VeyoTheme.accent : VeyoTheme.surfaceElevated, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            Divider().overlay(VeyoTheme.border.opacity(0.5))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("时间线手剪磁吸节拍")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("手动拖拽片段尾端时自动吸附附近节拍点 (±0.1s)")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $draftConfig.snapToBeatsEnabled)
                    .labelsHidden()
                    .tint(VeyoTheme.accent)
            }
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - Sticky Bottom CTA

    private func stickyApplyFooter(clip: WorkspaceAudioClip) -> some View {
        let clipCount = viewModel.workspaceTimeline.clips.count
        let cutCount = previewCutOffsets.count
        return VStack(spacing: 8) {
            HStack {
                if draftConfig.mode == .markersOnly {
                    Text("仅在音频轨展示节拍/高潮参考点")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                } else {
                    Text("将对齐 \(clipCount) 个片段 · 可用卡点 \(cutCount) 个")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
                if !viewModel.workspaceUndoStack.isEmpty {
                    Button("撤销上次") {
                        viewModel.undoWorkspaceEdit()
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                }
            }

            Button {
                stopAudition()
                viewModel.applyWorkspaceBeatSync(config: draftConfig)
                dismiss()
            } label: {
                Label(
                    draftConfig.mode == .markersOnly ? "仅保留音轨参考点" : "一键应用卡点到时间线",
                    systemImage: draftConfig.mode == .markersOnly ? "mappin.and.ellipse" : "sparkles"
                )
                .font(.subheadline.weight(.bold))
                .foregroundStyle(clip.beatAnalysis == nil ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    clip.beatAnalysis == nil ? VeyoTheme.controlSurface : VeyoTheme.accent,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(clip.beatAnalysis == nil || viewModel.isAnalyzingWorkspaceBeats)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(VeyoTheme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VeyoTheme.border)
                .frame(height: 0.5)
        }
    }

    // MARK: - Local Entry Audition

    private func toggleAudition(clip: WorkspaceAudioClip) {
        if isAuditioningEntry {
            stopAudition()
            return
        }
        let url = WorkspaceMusicStorage.resolveLocalURL(forRelativePath: clip.localRelativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let player = AVPlayer(url: url)
        let target = CMTime(seconds: entrySeconds, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        previewPlayer = player
        isAuditioningEntry = true
    }

    private func stopAudition() {
        previewPlayer?.pause()
        previewPlayer = nil
        isAuditioningEntry = false
    }

    private func formatTimecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let m = Int(clamped) / 60
        let s = Int(clamped) % 60
        let tenths = Int((clamped - floor(clamped)) * 10)
        return String(format: "%02d:%02d.%d", m, s, tenths)
    }
}
