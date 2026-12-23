import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore

/// Unified Home Screen "素材库 (Asset Hub)" governing Music, LUTs, and Presets
/// with a single Google Drive Master Manifest (`manifest.json`) and unified local storage management.
struct AssetHubView: View {
    @Bindable var viewModel: DarkroomViewModel
    var showsEmbeddedHeader: Bool = true

    private enum AssetSubLibrary: String, CaseIterable, Identifiable {
        case music = "音乐库"
        case luts = "LUTs 库"
        case presets = "预设库"

        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .music: "music.note"
            case .luts: "cube.transparent"
            case .presets: "swatchpalette"
            }
        }
    }

    @State private var activeSubLibrary: AssetSubLibrary = .music
    @State private var isShowingDriveConfigSheet: Bool = false
    @State private var isShowingLUTFileImporter: Bool = false
    @State private var deletingLUT: ImportedVideoLUT? = nil
    @State private var deletingVideoPreset: VideoFilmLookPreset? = nil

    private var isDriveConnected: Bool {
        !viewModel.workspaceMusicCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsEmbeddedHeader {
                hubHeader
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
            } else {
                compactEmbeddedStatusBar
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
            }

            subLibrarySwitcher
                .padding(.horizontal, showsEmbeddedHeader ? 18 : 16)
                .padding(.bottom, 10)

            Group {
                switch activeSubLibrary {
                case .music:
                    MusicLibraryView(viewModel: viewModel, showsEmbeddedHeader: false)
                case .luts:
                    lutsLibraryContent
                case .presets:
                    presetsLibraryContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(VeyoTheme.canvas)
        .onAppear {
            if isDriveConnected && viewModel.workspaceMusicCatalogTracks.isEmpty && viewModel.cloudLUTEntries.isEmpty {
                viewModel.refreshWorkspaceMusicCatalog()
            }
        }
        .sheet(isPresented: $isShowingDriveConfigSheet) {
            GoogleDriveManifestConfigSheet(viewModel: viewModel)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $isShowingLUTFileImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                viewModel.importCubeLUTs(from: urls)
            }
        }
        .alert("删除 LUT", isPresented: Binding(
            get: { deletingLUT != nil },
            set: { if !$0 { deletingLUT = nil } }
        )) {
            Button("取消", role: .cancel) { deletingLUT = nil }
            Button("确认删除", role: .destructive) {
                if let lut = deletingLUT {
                    viewModel.deleteImportedVideoLUT(lut)
                }
                deletingLUT = nil
            }
        } message: {
            if let lut = deletingLUT {
                Text("确定删除本地 3D LUT「\(lut.name)」吗？")
            }
        }
        .alert("删除视频预设", isPresented: Binding(
            get: { deletingVideoPreset != nil },
            set: { if !$0 { deletingVideoPreset = nil } }
        )) {
            Button("取消", role: .cancel) { deletingVideoPreset = nil }
            Button("确认删除", role: .destructive) {
                if let preset = deletingVideoPreset {
                    viewModel.deleteUserVideoPreset(id: preset.id)
                }
                deletingVideoPreset = nil
            }
        } message: {
            if let preset = deletingVideoPreset {
                Text("确定删除自定义视频预设「\(preset.name)」吗？")
            }
        }
    }

    // MARK: - Top Header & Sub-Library Switcher

    private var compactEmbeddedStatusBar: some View {
        HStack(spacing: 8) {
            Text("音乐 \(viewModel.musicLibrary.items.count) · LUTs \(viewModel.importedVideoLUTs.count) · 预设 \(viewModel.activeUserPresets.count + viewModel.userVideoPresets.count)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(VeyoTheme.textSecondary)
                .lineLimit(1)

            Spacer()

            Button {
                isShowingDriveConfigSheet = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isDriveConnected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Image(systemName: "externaldrive.badge.icloud")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isDriveConnected ? "Drive 已连" : "连接 Drive")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(
                    Capsule().stroke(VeyoTheme.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            if isDriveConnected {
                Button {
                    viewModel.refreshWorkspaceMusicCatalog()
                } label: {
                    Group {
                        if viewModel.isLoadingWorkspaceMusicCatalog {
                            ProgressView().scaleEffect(0.68).tint(VeyoTheme.accent)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                    }
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.surface, in: Circle())
                    .overlay(Circle().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isLoadingWorkspaceMusicCatalog)
            }
        }
    }

    private var hubHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("素材库")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("音乐 \(viewModel.musicLibrary.items.count) · LUTs \(viewModel.importedVideoLUTs.count) · 预设 \(viewModel.activeUserPresets.count + viewModel.userVideoPresets.count)")
                    .font(.system(size: 12))
                    .foregroundStyle(VeyoTheme.textSecondary)
            }

            Spacer()

            Button {
                isShowingDriveConfigSheet = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isDriveConnected ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Image(systemName: "externaldrive.badge.icloud")
                        .font(.system(size: 12, weight: .semibold))
                    Text(isDriveConnected ? "Drive 已连" : "连接 Drive")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(
                    Capsule().stroke(VeyoTheme.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            if isDriveConnected {
                Button {
                    viewModel.refreshWorkspaceMusicCatalog()
                } label: {
                    Group {
                        if viewModel.isLoadingWorkspaceMusicCatalog {
                            ProgressView().scaleEffect(0.75).tint(VeyoTheme.accent)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                    }
                    .frame(width: 32, height: 32)
                    .background(VeyoTheme.surface, in: Circle())
                    .overlay(Circle().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isLoadingWorkspaceMusicCatalog)
            }
        }
    }

    private var subLibrarySwitcher: some View {
        HStack(spacing: 8) {
            ForEach(AssetSubLibrary.allCases) { tab in
                let isSelected = activeSubLibrary == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activeSubLibrary = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 12, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? VeyoTheme.accent : VeyoTheme.surface)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Sub-Library 2: LUTs Library

    private var lutsLibraryContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Button {
                        isShowingLUTFileImporter = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("导入本地 .cube LUT")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        isShowingDriveConfigSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "icloud.and.arrow.down")
                                .font(.system(size: 13, weight: .semibold))
                            Text("云端 LUT")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(VeyoTheme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)

                if !viewModel.cloudLUTEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Google Drive 云端 LUTs")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .padding(.horizontal, 18)

                        ForEach(viewModel.cloudLUTEntries) { entry in
                            cloudLUTRow(entry)
                                .padding(.horizontal, 18)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("本地已安装 LUTs（\(viewModel.importedVideoLUTs.count)）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .padding(.horizontal, 18)

                    if viewModel.importedVideoLUTs.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "cube.transparent")
                                .font(.system(size: 32))
                                .foregroundStyle(VeyoTheme.textMuted)
                            Text("暂未导入 3D LUT")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                            Text("导入的 .cube 文件会自动出现在所有视频调色工程的 LUT 面板中。")
                                .font(.system(size: 12))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 18)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 18)
                    } else {
                        ForEach(viewModel.importedVideoLUTs) { lut in
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(VeyoTheme.accent.opacity(0.16))
                                        .frame(width: 40, height: 40)
                                    Image(systemName: "cube.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(VeyoTheme.accent)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(lut.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(lut.gridSize)³ 3D LUT · .cube")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                }

                                Spacer()

                                Button(role: .destructive) {
                                    deletingLUT = lut
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.red.opacity(0.85))
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.bottom, 28)
        }
    }

    private func cloudLUTRow(_ entry: VeyoCloudLUTEntry) -> some View {
        let isDownloading = viewModel.downloadingCloudLUTID == entry.id
        let isInstalled = viewModel.importedVideoLUTs.contains { $0.name == entry.title }

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.teal.opacity(0.16))
                    .frame(width: 38, height: 38)
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 15))
                    .foregroundStyle(.teal)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let space = entry.inputSpace, !space.isEmpty {
                        Text(space)
                            .foregroundStyle(.teal)
                    }
                    if let cat = entry.category, !cat.isEmpty {
                        Text(cat)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(VeyoTheme.textSecondary)
            }

            Spacer()

            if isDownloading {
                ProgressView().tint(.teal)
            } else if isInstalled {
                Text("已安装")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.teal.opacity(0.15), in: Capsule())
            } else {
                Button {
                    viewModel.downloadAndInstallCloudLUT(entry)
                } label: {
                    Text("下载")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Sub-Library 3: Presets Library

    private var presetsLibraryContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("暗房与视频预设库")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("照片内置 \(viewModel.builtInPresets.count) · 视频滤镜 \(VideoFilmLookPreset.builtInPresets.count) · 自定义 \(viewModel.activeUserPresets.count + viewModel.userVideoPresets.count)")
                            .font(.system(size: 12))
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "swatchpalette.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(VeyoTheme.accent)
                }
                .padding(14)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
                .padding(.horizontal, 18)

                if !viewModel.cloudPresetEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Google Drive 云端预设（\(viewModel.cloudPresetEntries.count)）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .padding(.horizontal, 18)

                        ForEach(viewModel.cloudPresetEntries) { entry in
                            HStack(spacing: 12) {
                                Image(systemName: "icloud")
                                    .foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.title)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                    if let summary = entry.summary ?? entry.category {
                                        Text(summary)
                                            .font(.system(size: 11))
                                            .foregroundStyle(VeyoTheme.textSecondary)
                                    }
                                }
                                Spacer()
                                Text(entry.target == "video" ? "视频" : "照片")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.teal)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.teal.opacity(0.14), in: Capsule())
                            }
                            .padding(12)
                            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 18)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("我的照片预设（\(viewModel.activeUserPresets.count)）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .padding(.horizontal, 18)

                    if viewModel.activeUserPresets.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 28))
                                .foregroundStyle(VeyoTheme.textMuted)
                            Text("还没有自定义照片预设")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                            Text("在照片暗房中调色后点击「保存为预设」，会自动出现在这里并支持局域网同步到 Mac。")
                                .font(.system(size: 12))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                        .padding(.horizontal, 18)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 18)
                    } else {
                        ForEach(viewModel.activeUserPresets) { preset in
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(VeyoTheme.accent.opacity(0.14))
                                        .frame(width: 38, height: 38)
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 15))
                                        .foregroundStyle(VeyoTheme.accent)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                    Text(preset.subtitle.isEmpty ? "自定义照片预设" : preset.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                }
                                Spacer()
                                Text("照片")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                            .padding(.horizontal, 18)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("我的视频预设（\(viewModel.userVideoPresets.count)）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .padding(.horizontal, 18)

                    if viewModel.userVideoPresets.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "film.stack")
                                .font(.system(size: 28))
                                .foregroundStyle(VeyoTheme.textMuted)
                            Text("还没有自定义视频预设")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                            Text("在视频暗房「滤镜」页点击「存预设」，即可将当前一级调色、色轮、曲线、HSL 与氛围特效保存复用。")
                                .font(.system(size: 12))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                        .padding(.horizontal, 18)
                        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 18)
                    } else {
                        ForEach(viewModel.userVideoPresets) { preset in
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.orange.opacity(0.14))
                                        .frame(width: 38, height: 38)
                                    Image(systemName: "camera.filters")
                                        .font(.system(size: 15))
                                        .foregroundStyle(.orange)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .lineLimit(1)
                                    Text(preset.summary.isEmpty ? "自定义视频预设" : preset.summary)
                                        .font(.system(size: 11))
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    deletingVideoPreset = preset
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.red.opacity(0.85))
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.bottom, 28)
        }
    }
}

/// Unified Google Drive Master Manifest (`manifest.json`) configuration sheet.
private struct GoogleDriveManifestConfigSheet: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var manifestInput: String = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Google Drive 总清单链接（manifest.json）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("粘贴 manifest.json 分享链接或文件 ID", text: $manifestInput)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(11)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }

                Text("绑定 1 个公开共享的 manifest.json，即可同时管理你的 Google Drive 音乐库、LUTs 库（.cube）与预设库；同时也向下兼容仅含音乐的 catalog.json。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                if let name = viewModel.workspaceMusicCatalogName, !name.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("已连接：\(name)（音乐 \(viewModel.workspaceMusicCatalogTracks.count) · LUT \(viewModel.cloudLUTEntries.count) · 预设 \(viewModel.cloudPresetEntries.count)）")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(10)
                    .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                }

                if let err = viewModel.workspaceMusicErrorMessage {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                }

                Spacer()

                Button {
                    viewModel.saveAndFetchWorkspaceMusicCatalog(urlString: manifestInput)
                    dismiss()
                } label: {
                    Text("保存并同步云端素材库")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.teal, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(18)
            .background(Color(white: 0.08).ignoresSafeArea())
            .navigationTitle("Google Drive 云端素材库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                manifestInput = viewModel.workspaceMusicCatalogURL
            }
        }
        .preferredColorScheme(.dark)
    }
}
