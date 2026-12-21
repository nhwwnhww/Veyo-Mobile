import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore

/// Transferable movie wrapper for extracting audio from a video picked via `PhotosPicker`.
private struct PickedVideoFile: Transferable {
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

/// Music picker sheet supporting Public Google Drive Catalog (`catalog.json`),
/// Photos video audio extraction, and local Files import.
public struct WorkspaceMusicSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss

    private enum MusicTab: String, CaseIterable, Identifiable {
        case cloud = "云端曲库"
        case extract = "视频提取"
        case files = "本地文件"

        var id: String { rawValue }
    }

    @State private var activeTab: MusicTab = .cloud
    @State private var catalogInput: String = ""
    @State private var isEditingCatalogURL: Bool = false
    @State private var selectedCategory: String = "全部"
    @State private var isShowingAudioFileImporter: Bool = false
    @State private var pickedVideoItem: PhotosPickerItem? = nil

    public init(viewModel: DarkroomViewModel) {
        self.viewModel = viewModel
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
                Picker("音乐来源", selection: $activeTab) {
                    ForEach(MusicTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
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
                        viewModel.importLocalAudioFileToWorkspace(url: url)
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
                            viewModel.extractVideoAudioToWorkspace(videoURL: picked.url, title: "视频提取音频")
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

    // MARK: - Tab 1: Google Drive Public Catalog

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

    // MARK: - Tab 2: Extract Audio from Photos Video

    private var extractVideoTab: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(.teal)

            Text("从相册视频提取背景音乐")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)

            Text("选择一段包含配乐或现场声的视频，微影会自动无损分离出 M4A 音轨并加入下方音乐轨。")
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

    // MARK: - Tab 3: Local Files Import

    private var localFilesTab: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(.teal)

            Text("从「文件」导入音频")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)

            Text("支持 MP3、M4A、WAV、AIFF 格式；如果手机已安装 Google Drive App，也可直接在系统「文件」选择器中浏览你的云盘文件夹。")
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
