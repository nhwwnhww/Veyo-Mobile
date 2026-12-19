import SwiftUI
import VeyoMobileCore

private enum ProjectHomeFilter: String, CaseIterable, Identifiable {
    case all
    case photo
    case video

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: "全部"
        case .photo: "照片暗房"
        case .video: "视频工作流"
        }
    }
}

struct ProjectsHomeView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var activeFilter: ProjectHomeFilter = .all
    @State private var isShowingCreateSheet = false
    @State private var renamingProject: VeyoProject?
    @State private var deletingProject: VeyoProject?
    @State private var handoffProject: VeyoProject?
    @State private var isShowingLANSyncSheet = false
    @ObservedObject private var lanSync: MobileLANSyncManager
    @Namespace private var filterPillNamespace

    init(viewModel: DarkroomViewModel) {
        self._viewModel = Bindable(viewModel)
        self._lanSync = ObservedObject(wrappedValue: viewModel.lanSync)
    }

    private static let dateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private var filteredProjects: [VeyoProject] {
        viewModel.projects.filter { project in
            switch activeFilter {
            case .all: return true
            case .photo: return project.workflowMode == .photo
            case .video: return project.workflowMode == .video
            }
        }
    }

    private var defaultCreateMode: ProjectWorkflowMode {
        activeFilter == .photo ? .photo : .video
    }

    var body: some View {
        VStack(spacing: 12) {
            headerBar
                .padding(.horizontal, 16)
                .padding(.top, 6)

            modeFilterBar
                .padding(.horizontal, 16)

            if viewModel.projects.isEmpty {
                emptyProjectsPrompt
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredProjects.isEmpty {
                emptyFilteredPrompt
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredProjects) { project in
                            projectCard(project)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
        .sheet(isPresented: $isShowingCreateSheet) {
            CreateProjectSheet(initialMode: defaultCreateMode) { validName, selectedMode in
                viewModel.createAndOpenProject(name: validName, workflowMode: selectedMode)
            }
            .presentationDetents([.height(370)])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $renamingProject) { project in
            ProjectNameSheet(
                title: "重命名项目",
                confirmLabel: "保存",
                initialName: project.name
            ) { validName in
                viewModel.renameProject(id: project.id, newName: validName)
            }
            .presentationDetents([.height(230)])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $handoffProject) { project in
            ProjectHandoffExportSheet(project: project)
                .presentationDetents([.height(430)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingLANSyncSheet) {
            LANSyncSheetView(lanSync: lanSync, projects: viewModel.projects)
        }
        .onAppear {
            lanSync.start()
        }
        .alert("删除项目索引？", isPresented: Binding(
            get: { deletingProject != nil },
            set: { if !$0 { deletingProject = nil } }
        )) {
            Button("取消", role: .cancel) {}
            Button("删除索引", role: .destructive) {
                if let target = deletingProject {
                    viewModel.deleteProject(id: target.id)
                }
                deletingProject = nil
            }
        } message: {
            Text("仅删除「\(deletingProject?.name ?? "")」的轻量索引与缩略图缓存，绝不会删除您外接读卡器、文件或相册中的任何原始素材。")
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image("VeyoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text("微影 · 项目")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
            }

            Spacer()

            Button {
                isShowingLANSyncSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "wifi")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(lanSync.discoveredPeers.isEmpty ? VeyoTheme.textPrimary : .green)
                    Text(lanSync.discoveredPeers.isEmpty ? "同步" : "Mac 在线")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    lanSync.discoveredPeers.isEmpty ? VeyoTheme.surface : Color.green.opacity(0.18),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)

            Button {
                isShowingCreateSheet = true
            } label: {
                Label("新建项目", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(VeyoTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(minHeight: 40)
    }

    private var modeFilterBar: some View {
        HStack(spacing: 3) {
            ForEach(ProjectHomeFilter.allCases) { filter in
                let isSelected = activeFilter == filter
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        activeFilter = filter
                    }
                } label: {
                    Text(filter.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(VeyoTheme.activePill)
                                    .matchedGeometryEffect(id: "projectHomeFilterPill", in: filterPillNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(VeyoTheme.surface, in: Capsule())
        .overlay(
            Capsule()
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var emptyProjectsPrompt: some View {
        VStack(spacing: 18) {
            Image("VeyoLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            VStack(spacing: 6) {
                Text("请先新建项目再导入素材")
                    .font(.headline)
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("支持「照片暗房」与「视频工作流」双模式，零拷贝纯索引架构，不复制原片到手机。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                isShowingCreateSheet = true
            } label: {
                Label("新建项目", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
            }
            .buttonStyle(.borderedProminent)
            .tint(VeyoTheme.accent)
        }
        .padding(28)
    }

    private var emptyFilteredPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: activeFilter == .photo ? "camera.aperture" : "film.stack")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(VeyoTheme.textMuted)
            Text("暂无\(activeFilter.displayName)项目")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Button {
                isShowingCreateSheet = true
            } label: {
                Label("新建\(activeFilter.displayName)", systemImage: "plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(VeyoTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(28)
    }

    private func projectCard(_ project: VeyoProject) -> some View {
        let mode = project.workflowMode
        let isLiveOnMac = lanSync.discoveredPeers.contains { peer in
            peer.platform == .macOS && peer.projects.contains {
                $0.id == project.id || $0.name.caseInsensitiveCompare(project.name) == .orderedSame
            }
        }
        let isImportedToMac = (project.lastSyncedToMacAt != nil) || isLiveOnMac

        return HStack(spacing: 0) {
            Button {
                viewModel.openProject(project)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(VeyoTheme.canvas)
                        if let cover = viewModel.projectCoverThumbnails[project.id] {
                            Image(uiImage: cover)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: mode.systemImage)
                                .font(.title3)
                                .foregroundStyle(VeyoTheme.textMuted)
                        }
                    }
                    .frame(width: 88, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(project.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .lineLimit(1)

                            HStack(spacing: 3) {
                                Image(systemName: mode.systemImage)
                                    .font(.system(size: 8, weight: .semibold))
                                Text(mode.shortBadge)
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(mode == .video ? VeyoTheme.accent : VeyoTheme.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                        }

                        HStack(spacing: 8) {
                            Text("\(project.entries.count) 个素材")
                            Text("·")
                            Text(Self.dateFormatter.localizedString(for: project.updatedAt, relativeTo: Date()))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                    }

                    Spacer(minLength: 6)

                    if isImportedToMac {
                        HStack(spacing: 4) {
                            if isLiveOnMac {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 5, height: 5)
                            } else {
                                Image(systemName: "laptopcomputer")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            Text("已导入电脑")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(isLiveOnMac ? Color.green : VeyoTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (isLiveOnMac ? Color.green.opacity(0.14) : VeyoTheme.accent.opacity(0.12)),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(
                                    isLiveOnMac ? Color.green.opacity(0.32) : VeyoTheme.accent.opacity(0.24),
                                    lineWidth: 0.75
                                )
                        )
                    }
                }
                .padding(.vertical, 10)
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    handoffProject = project
                } label: {
                    Label("导到电脑（AirDrop）", systemImage: "laptopcomputer")
                }

                Divider()

                let targetMode: ProjectWorkflowMode = mode == .photo ? .video : .photo
                Button {
                    viewModel.setProjectWorkflowMode(id: project.id, mode: targetMode)
                } label: {
                    Label("切换为\(targetMode.displayName)", systemImage: targetMode.systemImage)
                }

                Button {
                    renamingProject = project
                } label: {
                    Label("重命名", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    deletingProject = project
                } label: {
                    Label("删除项目索引", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .padding(.trailing, 10)
        }
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}

private struct CreateProjectSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onConfirm: (String, ProjectWorkflowMode) -> Void

    @State private var draftName: String = ""
    @State private var selectedMode: ProjectWorkflowMode
    @FocusState private var isFieldFocused: Bool

    init(initialMode: ProjectWorkflowMode, onConfirm: @escaping (String, ProjectWorkflowMode) -> Void) {
        self._selectedMode = State(initialValue: initialMode)
        self.onConfirm = onConfirm
    }

    private var validatedName: String? {
        VeyoProject.validatedName(draftName)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    ForEach(ProjectWorkflowMode.allCases) { mode in
                        let isSelected = selectedMode == mode
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                selectedMode = mode
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: mode.systemImage)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                                    Spacer()
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 15))
                                        .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textMuted)
                                }
                                Text(mode.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                Text(mode.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(VeyoTheme.textSecondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isSelected ? VeyoTheme.accent.opacity(0.12) : VeyoTheme.surface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 1.5 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                TextField("请输入项目名称（必填）", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFieldFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        submitIfValid()
                    }

                Button {
                    submitIfValid()
                } label: {
                    Text("建立\(selectedMode.displayName)项目")
                        .font(.headline)
                        .foregroundStyle(validatedName == nil ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
                .disabled(validatedName == nil)

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("新建项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                isFieldFocused = true
            }
        }
    }

    private func submitIfValid() {
        guard let valid = validatedName else { return }
        onConfirm(valid, selectedMode)
        dismiss()
    }
}

private struct ProjectNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let confirmLabel: String
    let onConfirm: (String) -> Void

    @State private var draftName: String
    @FocusState private var isFieldFocused: Bool

    init(title: String, confirmLabel: String, initialName: String, onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.confirmLabel = confirmLabel
        self.onConfirm = onConfirm
        self._draftName = State(initialValue: initialName)
    }

    private var validatedName: String? {
        VeyoProject.validatedName(draftName)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("项目仅保存零拷贝来源索引与调色参数，不复制原片。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)

                TextField("请输入项目名称（必填）", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFieldFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        submitIfValid()
                    }

                Button {
                    submitIfValid()
                } label: {
                    Text(confirmLabel)
                        .font(.headline)
                        .foregroundStyle(validatedName == nil ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
                .disabled(validatedName == nil)

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                isFieldFocused = true
            }
        }
    }

    private func submitIfValid() {
        guard let valid = validatedName else { return }
        onConfirm(valid)
        dismiss()
    }
}

private struct ProjectHandoffExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let project: VeyoProject

    @State private var exportedURL: URL?
    @State private var byteCount: Int = 0
    @State private var errorMessage: String?

    private var photoCount: Int {
        project.entries.filter { $0.assetType == .photo }.count
    }

    private var videoCount: Int {
        project.entries.filter { $0.assetType == .video }.count
    }

    private var ratedCount: Int {
        project.entries.filter { $0.rating > 0 }.count
    }

    private var editedCount: Int {
        project.entries.filter(\.isEdited).count
    }

    private var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(project.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Text(".veyopack")
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                    }

                    HStack(spacing: 12) {
                        if photoCount > 0 {
                            Label("\(photoCount) 张照片", systemImage: "photo")
                        }
                        if videoCount > 0 {
                            Label("\(videoCount) 段视频", systemImage: "film")
                        }
                        Label("\(ratedCount) 已评分", systemImage: "star.fill")
                        Label("\(editedCount) 已调色", systemImage: "slider.horizontal.3")
                    }
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)

                    if byteCount > 0 {
                        Text("接力包体积：\(formattedSize) · 零拷贝，仅含评分与调色参数，不含原片")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textMuted)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Label("AirDrop 接力到 MacBook", systemImage: "paperplane.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)

                    Text("1. 点击下方按钮，在系统分享面板选择「隔空投送 (AirDrop)」发送到你的 MacBook。")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Text("2. MacBook 收到 .veyopack 文件后，直接双击即可唤醒 Veyo 桌面端并一键合并参数。")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if project.entries.isEmpty {
                    Text("当前项目还没有任何素材，先导入并挑片/调色后再导出。")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                } else if let exportedURL {
                    ShareLink(
                        item: exportedURL,
                        subject: Text(project.name),
                        message: Text("Veyo 手机接力包（仅含评分与调色参数，不含原片）")
                    ) {
                        Label("通过 AirDrop 发送到 Mac", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack {
                        ProgressView()
                        Text("正在打包接力文件…")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("导到电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                prepareHandoffFile()
            }
        }
    }

    private func prepareHandoffFile() {
        guard !project.entries.isEmpty else { return }
        do {
            let result = try VeyoHandoffPack.writeTemporaryFile(for: project)
            exportedURL = result.url
            byteCount = result.byteCount
            errorMessage = nil
        } catch {
            errorMessage = "生成接力包失败：\(error.localizedDescription)"
        }
    }
}
