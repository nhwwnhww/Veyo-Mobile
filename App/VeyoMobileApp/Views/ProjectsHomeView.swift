import SwiftUI
import VeyoMobileCore

struct ProjectsHomeView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var isShowingCreateSheet = false
    @State private var renamingProject: VeyoProject?
    @State private var deletingProject: VeyoProject?

    private static let dateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        VStack(spacing: 12) {
            headerBar
                .padding(.horizontal, 16)
                .padding(.top, 6)

            if viewModel.projects.isEmpty {
                emptyProjectsPrompt
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(viewModel.projects) { project in
                            projectCard(project)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
        .sheet(isPresented: $isShowingCreateSheet) {
            ProjectNameSheet(
                title: "新建项目",
                confirmLabel: "建立项目",
                initialName: ""
            ) { validName in
                viewModel.createAndOpenProject(name: validName)
            }
            .presentationDetents([.height(230)])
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
                Text("Veyo Mobile 采用零拷贝纯索引架构，不复制原始视频到手机沙盒，不占用额外存储空间。")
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

    private func projectCard(_ project: VeyoProject) -> some View {
        HStack(spacing: 12) {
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
                            Image(systemName: "film.stack")
                                .font(.title3)
                                .foregroundStyle(VeyoTheme.textMuted)
                        }
                    }
                    .frame(width: 88, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            Text("\(project.entries.count) 个素材")
                            Text("·")
                            Text(Self.dateFormatter.localizedString(for: project.updatedAt, relativeTo: Date()))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Menu {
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
            }
        }
        .padding(10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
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
