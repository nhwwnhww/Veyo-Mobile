import SwiftUI
import VeyoMobileCore

struct ExportSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var isShowingShareSheet = false
    @State private var isShowingExportSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let exportedURL = viewModel.exportedFileURL {
                    completedView(exportedURL: exportedURL)
                } else {
                    settingsAndProgressView
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("导出 Rec.709 MP4")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(viewModel.isExporting ? "取消" : "关闭") {
                        viewModel.dismissExportSheet()
                    }
                }
                if viewModel.exportedFileURL == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            isShowingExportSettings = true
                        } label: {
                            Label("导出设置", systemImage: "gearshape")
                        }
                        .disabled(viewModel.isExporting)
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let url = viewModel.exportedFileURL {
                ShareSheetView(items: [url])
            }
        }
        .sheet(isPresented: $isShowingExportSettings) {
            ExportSettingsSheetView(viewModel: viewModel)
        }
    }

    private var settingsAndProgressView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("快捷预设")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(ExportPresetKind.builtInPresets) { kind in
                                let active = viewModel.exportConfig.presetKind == kind
                                Button {
                                    withAnimation(.developPanelSpring) {
                                        viewModel.selectExportPresetKind(kind)
                                    }
                                } label: {
                                    Text(kind.videoShortTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(active ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            if viewModel.exportConfig.presetKind == .custom {
                                Text("自定义")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(VeyoTheme.onActivePill)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(VeyoTheme.activePill, in: Capsule())
                            }
                        }
                    }
                    .disabled(viewModel.isExporting)
                }

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("编码")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                        Picker("编码", selection: Binding(
                            get: { viewModel.exportConfig.videoCodec },
                            set: { newValue in viewModel.updateExportConfig { $0.videoCodec = newValue } }
                        )) {
                            ForEach(ExportVideoCodec.allCases) { codec in
                                Text(codec.displayName).tag(codec)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(viewModel.isExporting)
                    }

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("分辨率")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Picker("分辨率", selection: Binding(
                                get: { viewModel.exportConfig.videoResolution },
                                set: { newValue in viewModel.updateExportConfig { $0.videoResolution = newValue } }
                            )) {
                                ForEach(ExportResolution.allCases) { res in
                                    Text(res.shortName).tag(res)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(viewModel.isExporting)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("画质档位")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Picker("画质档位", selection: Binding(
                                get: { viewModel.exportConfig.videoQuality },
                                set: { newValue in viewModel.updateExportConfig { $0.videoQuality = newValue } }
                            )) {
                                ForEach(ExportVideoQuality.allCases) { q in
                                    Text(q.displayName).tag(q)
                                }
                            }
                            .pickerStyle(.segmented)
                            .disabled(viewModel.isExporting)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("帧率")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                        Picker("帧率", selection: Binding(
                            get: { viewModel.exportConfig.videoFrameRate },
                            set: { newValue in viewModel.updateExportConfig { $0.videoFrameRate = newValue } }
                        )) {
                            ForEach(ExportVideoFrameRate.allCases) { fps in
                                Text(fps.shortName).tag(fps)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(viewModel.isExporting)
                    }

                    Toggle(isOn: Binding(
                        get: { viewModel.exportConfig.videoIncludeAudio },
                        set: { newValue in viewModel.updateExportConfig { $0.videoIncludeAudio = newValue } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("保留原音轨")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(VeyoTheme.textPrimary)
                            Text(viewModel.exportConfig.videoIncludeAudio ? "保留原音轨（AAC 直通/转码）" : "静音导出（移除音轨）")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                    }
                    .tint(VeyoTheme.accent)
                    .disabled(viewModel.isExporting)
                }
                .padding(14)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )

                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.gearshape")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text(viewModel.exportConfig.estimatedVideoSizeText(
                        durationSeconds: viewModel.effectiveTrimmedDurationSeconds,
                        sourceWidth: viewModel.metadata?.pixelWidth ?? 1920,
                        sourceHeight: viewModel.metadata?.pixelHeight ?? 1080,
                        sourceFPS: viewModel.metadata?.nominalFrameRate ?? 30.0
                    ))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )

                if let progress = viewModel.exportProgress, viewModel.isExporting {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress.fraction)
                            .tint(VeyoTheme.accent)
                        HStack {
                            Text("已完成 \(progress.framesCompleted) 帧")
                            Spacer()
                            Text("\(Int((progress.fraction * 100).rounded()))%")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                    }
                }

                if let error = viewModel.exportErrorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.destructive)
                }

                Button {
                    viewModel.startExport()
                } label: {
                    Text(viewModel.isExporting ? "正在硬件加速导出…" : "开始导出 MP4")
                        .font(.headline)
                        .foregroundStyle(viewModel.isExporting ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
                .disabled(viewModel.isExporting)
            }
        }
    }

    private func completedView(exportedURL: URL) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(VeyoTheme.success)

            VStack(spacing: 4) {
                Text("Rec.709 MP4 导出完成")
                    .font(.headline)
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text(exportedURL.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }

            if viewModel.savedToPhotosSuccess {
                Label("已保存到系统相册", systemImage: "photo.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.success)
            }

            if let error = viewModel.exportErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.destructive)
            }

            VStack(spacing: 10) {
                Button {
                    viewModel.saveExportedVideoToPhotos()
                } label: {
                    Label("保存到系统相册", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(viewModel.savedToPhotosSuccess ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
                .disabled(viewModel.savedToPhotosSuccess)

                Button {
                    isShowingShareSheet = true
                } label: {
                    Label("调用系统分享面板", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(VeyoTheme.controlSurface)
            }

            Spacer(minLength: 4)
        }
    }
}

// MARK: - Unified Export Settings Sheet (Quick Presets + Photo + Video Customizer)

struct ExportSettingsSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ExportPresetKind.builtInPresets) { kind in
                                let active = viewModel.exportConfig.presetKind == kind
                                Button {
                                    withAnimation(.developPanelSpring) {
                                        viewModel.selectExportPresetKind(kind)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(kind.shortTitle)
                                            .font(.caption.weight(.bold))
                                        Text(kind.subtitle)
                                            .font(.system(size: 10))
                                            .opacity(active ? 0.82 : 0.72)
                                    }
                                    .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        active ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if viewModel.exportConfig.presetKind == .custom {
                        Label("当前为自定义参数组合", systemImage: "slider.horizontal.3")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.accent)
                    }
                } header: {
                    Text("快捷预设")
                }
                .listRowBackground(VeyoTheme.surface)

                Section {
                    Picker("文件格式", selection: Binding(
                        get: { viewModel.exportConfig.photoFormat },
                        set: { newVal in viewModel.updateExportConfig { $0.photoFormat = newVal } }
                    )) {
                        ForEach(PhotoExportFormat.allCases) { fmt in
                            Text(fmt.shortTitle).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("压缩画质")
                            Spacer()
                            Text(viewModel.exportConfig.photoFormat.supportsCompressionQuality
                                 ? "\(viewModel.exportConfig.photoQualityPercent)%"
                                 : "无损压缩")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(viewModel.exportConfig.photoFormat.supportsCompressionQuality ? VeyoTheme.accent : VeyoTheme.textMuted)
                        }
                        VeyoPrecisionSlider(
                            value: Binding(
                                get: { viewModel.exportConfig.photoQuality },
                                set: { newVal in viewModel.updateExportConfig { $0.photoQuality = newVal } }
                            ),
                            range: 0.60...1.00,
                            step: 0.01,
                            showsTicks: false
                        )
                        .disabled(!viewModel.exportConfig.photoFormat.supportsCompressionQuality)
                    }

                    Picker("尺寸限制", selection: Binding(
                        get: { viewModel.exportConfig.photoDimensionLimit },
                        set: { newVal in viewModel.updateExportConfig { $0.photoDimensionLimit = newVal } }
                    )) {
                        ForEach(PhotoExportDimensionLimit.allCases) { limit in
                            Text(limit.displayName).tag(limit)
                        }
                    }

                    Picker("色彩空间", selection: Binding(
                        get: { viewModel.exportConfig.photoColorSpace },
                        set: { newVal in viewModel.updateExportConfig { $0.photoColorSpace = newVal } }
                    )) {
                        ForEach(PhotoExportColorSpace.allCases) { cs in
                            Text(cs.displayName).tag(cs)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(isOn: Binding(
                        get: { viewModel.exportConfig.preserveEXIF },
                        set: { newVal in viewModel.updateExportConfig { $0.preserveEXIF = newVal } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("保留 EXIF 信息")
                            Text(viewModel.exportConfig.preserveEXIF
                                 ? "保留拍摄参数与原始地理位置"
                                 : "已移除相机参数与 GPS 定位（隐私保护）")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                    }
                    .tint(VeyoTheme.accent)
                } header: {
                    Text("照片设置")
                } footer: {
                    Text(viewModel.exportConfig.photoFormat.subtitle)
                }
                .listRowBackground(VeyoTheme.surface)

                Section {
                    Picker("视频编码", selection: Binding(
                        get: { viewModel.exportConfig.videoCodec },
                        set: { newVal in viewModel.updateExportConfig { $0.videoCodec = newVal } }
                    )) {
                        ForEach(ExportVideoCodec.allCases) { codec in
                            Text(codec.shortName).tag(codec)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("分辨率", selection: Binding(
                        get: { viewModel.exportConfig.videoResolution },
                        set: { newVal in viewModel.updateExportConfig { $0.videoResolution = newVal } }
                    )) {
                        ForEach(ExportResolution.allCases) { res in
                            Text(res.shortName).tag(res)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("画质档位", selection: Binding(
                        get: { viewModel.exportConfig.videoQuality },
                        set: { newVal in viewModel.updateExportConfig { $0.videoQuality = newVal } }
                    )) {
                        ForEach(ExportVideoQuality.allCases) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("帧率", selection: Binding(
                        get: { viewModel.exportConfig.videoFrameRate },
                        set: { newVal in viewModel.updateExportConfig { $0.videoFrameRate = newVal } }
                    )) {
                        ForEach(ExportVideoFrameRate.allCases) { fps in
                            Text(fps.shortName).tag(fps)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(isOn: Binding(
                        get: { viewModel.exportConfig.videoIncludeAudio },
                        set: { newVal in viewModel.updateExportConfig { $0.videoIncludeAudio = newVal } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("保留原音轨")
                            Text(viewModel.exportConfig.videoIncludeAudio
                                 ? "保留原音轨（AAC 直通/转码）"
                                 : "静音导出（移除音轨）")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                    }
                    .tint(VeyoTheme.accent)
                } header: {
                    Text("影片设置")
                } footer: {
                    Text("输出 8-bit Rec.709 MP4 · 当前：\(viewModel.exportConfig.videoSummaryText)")
                }
                .listRowBackground(VeyoTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(VeyoTheme.canvas)
            .navigationTitle("导出设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .tint(VeyoTheme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Top-Level Export Hub Tab (Filter + Apple Photos Selection + Serial Batch Export)

struct ExportHubView: View {
    @Bindable var viewModel: DarkroomViewModel
    let onRelinkFolder: () -> Void

    @AppStorage("veyo.mediaBin.columnDensity") private var columnDensityRaw: Int = MediaBinColumnDensity.two.rawValue
    @State private var editFilter: ExportEditFilter = .edited
    @State private var didApplyInitialFilter = false
    @State private var isSelectionMode = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var isShowingExportSettings = false
    @Namespace private var editFilterNamespace

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    private var columnDensity: MediaBinColumnDensity {
        MediaBinColumnDensity(rawValue: columnDensityRaw) ?? .two
    }

    private func gridColumns(isLandscape: Bool) -> [GridItem] {
        let spacing: CGFloat = (columnDensity == .four) ? 4 : 10
        let count: Int
        if isLandscape {
            switch columnDensity {
            case .one: count = 2
            case .two: count = 4
            case .four: count = 5
            }
        } else {
            count = columnDensity.rawValue
        }
        return Array(
            repeating: GridItem(.flexible(), spacing: spacing),
            count: count
        )
    }

    private var gridVerticalSpacing: CGFloat {
        switch columnDensity {
        case .one: return 14
        case .two: return 12
        case .four: return 4
        }
    }

    private var gridHorizontalPadding: CGFloat {
        columnDensity == .four ? 8 : 14
    }

    private var visibleItems: [MediaBinItem] {
        viewModel.exportFilteredItems(editFilter: editFilter)
    }

    private var visibleOnlineIDs: Set<UUID> {
        Set(visibleItems.filter { $0.availability == .available }.map(\.id))
    }

    private var areAllVisibleOnlineSelected: Bool {
        let online = visibleOnlineIDs
        return !online.isEmpty && online.isSubset(of: selectedIDs)
    }

    private var orderedSelectedItems: [MediaBinItem] {
        var seen: Set<UUID> = []
        var result: [MediaBinItem] = []
        for item in visibleItems where selectedIDs.contains(item.id) && item.availability == .available {
            seen.insert(item.id)
            result.append(item)
        }
        for item in viewModel.mediaItems where selectedIDs.contains(item.id) && item.availability == .available && !seen.contains(item.id) {
            result.append(item)
        }
        return result
    }

    private var selectedPhotoCount: Int {
        orderedSelectedItems.filter { $0.assetType == .photo }.count
    }

    private var selectedVideoCount: Int {
        orderedSelectedItems.filter { $0.assetType == .video }.count
    }

    private var showsPhotoFormatControl: Bool {
        if selectedPhotoCount > 0 { return true }
        if selectedVideoCount > 0 { return false }
        return visibleItems.contains { $0.assetType == .photo }
    }

    private var showsVideoFormatControl: Bool {
        if selectedVideoCount > 0 { return true }
        if selectedPhotoCount > 0 { return false }
        return visibleItems.contains { $0.assetType == .video }
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            VStack(spacing: isLandscape ? 8 : 10) {
                if isLandscape {
                    landscapeExportTopBar
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                } else if !viewModel.mediaItems.isEmpty {
                    exportHeaderAndFilters
                        .padding(.horizontal, 14)
                }

                if viewModel.mediaItems.isEmpty {
                    emptyStateView(
                        icon: "square.and.arrow.up.on.square",
                        title: "暂无可导出的素材",
                        subtitle: "请先在 Media Bin 导入照片或视频素材"
                    )
                } else if visibleItems.isEmpty {
                    filteredEmptyView
                } else {
                    ScrollView {
                        LazyVGrid(columns: gridColumns(isLandscape: isLandscape), spacing: gridVerticalSpacing) {
                            ForEach(visibleItems) { item in
                                let edited = viewModel.isItemEdited(item)
                                ExportMediaCardView(
                                    item: item,
                                    thumbnail: viewModel.thumbnails[item.id],
                                    isEdited: edited,
                                    density: columnDensity,
                                    isSelectionMode: isSelectionMode,
                                    isMultiSelected: selectedIDs.contains(item.id),
                                    formattedDate: Self.dateFormatter.string(from: item.captureDate),
                                    onTap: {
                                        if isSelectionMode {
                                            guard item.availability == .available else { return }
                                            toggleSelection(for: item.id)
                                        } else {
                                            Task {
                                                await viewModel.selectAndDevelop(item: item)
                                            }
                                        }
                                    },
                                    onLongPress: {
                                        guard item.availability == .available else { return }
                                        enterSelectionMode(selecting: item.id)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, gridHorizontalPadding)
                        .padding(.bottom, isSelectionMode ? 14 : 16)
                    }
                    .refreshable {
                        await viewModel.refreshMediaBinAvailability()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            if isSelectionMode {
                bottomExportBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if viewModel.isBatchExporting {
                batchExportProgressOverlay
                    .transition(.opacity)
            }
        }
        .sheet(
            isPresented: $viewModel.isShowingBatchShareSheet,
            onDismiss: {
                viewModel.cleanupBatchExportTempFiles()
            }
        ) {
            if !viewModel.batchExportedFileURLs.isEmpty {
                ShareSheetView(items: viewModel.batchExportedFileURLs)
            }
        }
        .sheet(isPresented: $isShowingExportSettings) {
            ExportSettingsSheetView(viewModel: viewModel)
        }
        .alert(
            viewModel.batchExportSummary?.cancelled == true ? "导出已取消" : "批量导出结果",
            isPresented: Binding(
                get: {
                    guard let summary = viewModel.batchExportSummary else { return false }
                    return summary.failedCount > 0 || summary.cancelled
                },
                set: { if !$0 { viewModel.batchExportSummary = nil } }
            )
        ) {
            Button("确定", role: .cancel) {
                viewModel.batchExportSummary = nil
            }
        } message: {
            if let summary = viewModel.batchExportSummary {
                Text(summaryMessage(summary))
            }
        }
        .onAppear {
            if !didApplyInitialFilter {
                editFilter = viewModel.editedItemCount > 0 ? .edited : .all
                didApplyInitialFilter = true
            }
        }
        .onChange(of: viewModel.activeProject?.id) { _, _ in
            exitSelectionMode()
            didApplyInitialFilter = false
            editFilter = viewModel.editedItemCount > 0 ? .edited : .all
        }
        .onChange(of: viewModel.mediaItems.map(\.id)) { _, validIDs in
            let availableSet = Set(viewModel.mediaItems.filter { $0.availability == .available }.map(\.id))
            selectedIDs = selectedIDs.intersection(availableSet)
            if validIDs.isEmpty && isSelectionMode {
                exitSelectionMode()
            }
        }
        .onChange(of: viewModel.isBatchExporting) { oldValue, newValue in
            if oldValue && !newValue {
                exitSelectionMode()
            }
        }
    }

    // MARK: - Landscape Top Bar

    private var landscapeExportTopBar: some View {
        HStack(spacing: 8) {
            DevelopLandscapeTabSwitcher(
                activeTab: viewModel.activeTab,
                availableTabs: viewModel.availableWorkspaceTabs,
                onSelect: { viewModel.switchTab(to: $0) }
            )

            if !viewModel.mediaItems.isEmpty {
                HStack(spacing: 2) {
                    ForEach(ExportEditFilter.allCases) { filter in
                        let active = editFilter == filter
                        let label = (filter == .edited && viewModel.editedItemCount > 0)
                            ? "\(filter.displayName) (\(viewModel.editedItemCount))"
                            : filter.displayName
                        Button {
                            withAnimation(.developPanelSpring) {
                                editFilter = filter
                            }
                        } label: {
                            Text(label)
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(active ? VeyoTheme.activePill : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            }

            Spacer(minLength: 4)

            if !viewModel.mediaItems.isEmpty {
                if isSelectionMode {
                    Button {
                        exitSelectionMode()
                    } label: {
                        Text("取消")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        if areAllVisibleOnlineSelected {
                            selectedIDs.subtract(visibleOnlineIDs)
                        } else {
                            selectedIDs.formUnion(visibleOnlineIDs)
                        }
                    } label: {
                        Text(areAllVisibleOnlineSelected ? "取消全选" : "全选")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(visibleOnlineIDs.isEmpty)
                } else {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.developPanelSpring) {
                            isSelectionMode = true
                        }
                    } label: {
                        Text("选择")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(visibleOnlineIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(visibleOnlineIDs.isEmpty)
                }
            }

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
        }
    }

    // MARK: - Top Header & Full Filter Toolbar

    private var exportHeaderAndFilters: some View {
        VStack(spacing: 8) {
            // Row 1: [ 已修改 | 全部 ] + 选择 / (取消 + 全选)
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(ExportEditFilter.allCases) { filter in
                        let active = editFilter == filter
                        let label = (filter == .edited && viewModel.editedItemCount > 0)
                            ? "\(filter.displayName) (\(viewModel.editedItemCount))"
                            : filter.displayName
                        Button {
                            withAnimation(.developPanelSpring) {
                                editFilter = filter
                            }
                        } label: {
                            Text(label)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background {
                                    if active {
                                        Capsule()
                                            .fill(VeyoTheme.activePill)
                                            .matchedGeometryEffect(id: "exportEditFilterPill", in: editFilterNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))

                Spacer(minLength: 4)

                if isSelectionMode {
                    Button {
                        exitSelectionMode()
                    } label: {
                        Text("取消")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        if areAllVisibleOnlineSelected {
                            selectedIDs.subtract(visibleOnlineIDs)
                        } else {
                            selectedIDs.formUnion(visibleOnlineIDs)
                        }
                    } label: {
                        Text(areAllVisibleOnlineSelected ? "取消全选" : "全选")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(visibleOnlineIDs.isEmpty)
                } else {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.developPanelSpring) {
                            isSelectionMode = true
                        }
                    } label: {
                        Text("选择")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(visibleOnlineIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(visibleOnlineIDs.isEmpty)
                }
            }

            if isSelectionMode {
                HStack(spacing: 6) {
                    Image(systemName: selectedIDs.isEmpty ? "hand.tap" : "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(selectedIDs.isEmpty ? VeyoTheme.textSecondary : VeyoTheme.accent)
                    Text(selectionHintText)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
                .transition(.opacity)
            }

            // Row 2: Media Type [ 全部 | 照片 | 影片 ] + Relink
            HStack(spacing: 6) {
                ForEach(MediaTypeFilter.allCases) { typeFilter in
                    let active = viewModel.filterState.mediaTypeFilter == typeFilter
                    Button {
                        viewModel.filterState.mediaTypeFilter = typeFilter
                    } label: {
                        Text(typeFilter.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if viewModel.missingItemCount > 0 {
                    Button(action: onRelinkFolder) {
                        Label("重新定位", systemImage: "link.badge.plus")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(VeyoTheme.warningAmber, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Row 3: Availability [ 全部 | 在線 | 離線 ] + [ 1列 | 2列 | 4列 ]
            HStack(spacing: 6) {
                ForEach(MediaAvailabilityFilter.allCases) { filter in
                    let active = viewModel.filterState.availabilityFilter == filter
                    let hasMissingWarning = filter == .missing && viewModel.missingItemCount > 0
                    let label = hasMissingWarning
                        ? "\(filter.displayName) (\(viewModel.missingItemCount))"
                        : filter.displayName
                    Button {
                        viewModel.filterState.availabilityFilter = filter
                    } label: {
                        Text(label)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(
                                active
                                    ? (filter == .missing ? VeyoTheme.onAccent : VeyoTheme.onActivePill)
                                    : (hasMissingWarning ? VeyoTheme.warningAmber : VeyoTheme.textSecondary)
                            )
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                active
                                    ? (filter == .missing ? VeyoTheme.warningAmber : VeyoTheme.activePill)
                                    : VeyoTheme.controlSurface,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    ForEach(MediaBinColumnDensity.allCases) { density in
                        let selected = columnDensity == density
                        Button {
                            withAnimation(.developPanelSpring) {
                                columnDensityRaw = density.rawValue
                            }
                        } label: {
                            Text(density.label)
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(selected ? VeyoTheme.activePill : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            }

            // Row 4: Star Rating Filter + Sort
            HStack(spacing: 8) {
                Button {
                    viewModel.toggleFilterComparison()
                } label: {
                    Text(viewModel.filterState.comparison.symbol)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 26, height: 26)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)

                HStack(spacing: 4) {
                    ForEach(1...5, id: \.self) { star in
                        let isHighlighted = (viewModel.filterState.ratingFilter ?? 0) >= star
                        Button {
                            viewModel.toggleRatingFilter(star)
                        } label: {
                            Image(systemName: isHighlighted ? "star.fill" : "star")
                                .font(.system(size: 13))
                                .foregroundStyle(isHighlighted ? VeyoTheme.ratingStar : VeyoTheme.textMuted)
                                .frame(width: 24, height: 26)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if viewModel.filterState.ratingFilter != nil {
                    Button {
                        viewModel.filterState.ratingFilter = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 4) {
                    ForEach(MediaSortField.allCases) { field in
                        let active = viewModel.filterState.sortField == field
                        Button {
                            viewModel.filterState.sortField = field
                        } label: {
                            Text(field.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(active ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        viewModel.toggleSortDirection()
                    } label: {
                        Image(systemName: viewModel.filterState.ascending ? "arrow.up" : "arrow.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .frame(width: 26, height: 26)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var selectionHintText: String {
        if selectedIDs.isEmpty {
            return "请点选要导出的素材"
        }
        var parts: [String] = []
        if selectedPhotoCount > 0 { parts.append("\(selectedPhotoCount) 张照片") }
        if selectedVideoCount > 0 { parts.append("\(selectedVideoCount) 段影片") }
        return "已选 \(selectedIDs.count) 项（\(parts.joined(separator: " · "))）"
    }

    // MARK: - Bottom Quick Export Bar (Selection Mode)

    private var bottomExportBar: some View {
        let count = orderedSelectedItems.count
        let primaryTitle = count > 0 ? "导出所选 (\(count))" : "导出所选"
        let activePresetKind = viewModel.exportConfig.presetKind

        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(ExportPresetKind.builtInPresets) { kind in
                            compactPresetPill(
                                kind.shortTitle,
                                active: activePresetKind == kind
                            ) {
                                withAnimation(.developPanelSpring) {
                                    viewModel.selectExportPresetKind(kind)
                                }
                            }
                        }

                        if activePresetKind == .custom {
                            compactPresetPill("自定义", active: true) {
                                isShowingExportSettings = true
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }

                Button {
                    isShowingExportSettings = true
                } label: {
                    Label("导出设置", systemImage: "gearshape")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(viewModel.exportConfig.summaryText(
                includesPhotos: showsPhotoFormatControl,
                includesVideos: showsVideoFormatControl
            ))
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(VeyoTheme.textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Button {
                    let ids = orderedSelectedItems.map(\.id)
                    viewModel.startBatchExport(itemIDs: ids, destination: .photoLibrary)
                } label: {
                    Label(primaryTitle, systemImage: "square.and.arrow.down")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(count > 0 ? VeyoTheme.onAccent : VeyoTheme.textMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            count > 0 ? VeyoTheme.accent : VeyoTheme.controlSurface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(count == 0 || viewModel.isBatchExporting)

                Button {
                    let ids = orderedSelectedItems.map(\.id)
                    viewModel.startBatchExport(itemIDs: ids, destination: .shareSheet)
                } label: {
                    Label("分享/存文件", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(count > 0 ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(
                            count > 0 ? VeyoTheme.controlSurface : VeyoTheme.controlSurface.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(count == 0 || viewModel.isBatchExporting)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private func compactPresetPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(active ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Progress Overlay & Empty States

    private var batchExportProgressOverlay: some View {
        ZStack {
            VeyoTheme.canvas.opacity(0.76)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                HStack {
                    Text("正在导出 \(viewModel.batchExportCurrentIndex) / \(viewModel.batchExportTotalCount)")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Spacer()
                    Text("\(Int((viewModel.batchExportOverallProgress * 100).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(VeyoTheme.accent)
                }

                Text(viewModel.batchExportCurrentFilename)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ProgressView(value: viewModel.batchExportOverallProgress)
                    .tint(VeyoTheme.accent)

                Button("取消导出") {
                    viewModel.cancelBatchExport()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.destructive)
                .padding(.top, 4)
            }
            .padding(20)
            .frame(maxWidth: 320)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .padding(.horizontal, 28)
        }
    }

    private var filteredEmptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: editFilter == .edited ? "slider.horizontal.3" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 34))
                .foregroundStyle(VeyoTheme.textMuted)
            Text(editFilter == .edited ? "暂无已修改调色的素材" : "没有符合筛选条件的素材")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            HStack(spacing: 10) {
                if editFilter == .edited {
                    Button {
                        withAnimation(.developPanelSpring) {
                            editFilter = .all
                        }
                    } label: {
                        Text("查看全部素材")
                            .foregroundStyle(VeyoTheme.onAccent)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(VeyoTheme.accent)
                }
                if viewModel.filterState != MediaBinFilterState() {
                    Button("清除筛选条件") {
                        viewModel.filterState = MediaBinFilterState()
                    }
                    .buttonStyle(.bordered)
                    .tint(VeyoTheme.controlSurface)
                    .foregroundStyle(VeyoTheme.textPrimary)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyStateView(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 36))
                .foregroundStyle(VeyoTheme.textMuted)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Selection Helpers

    private func enterSelectionMode(selecting id: UUID) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.developPanelSpring) {
            isSelectionMode = true
            selectedIDs.insert(id)
        }
    }

    private func exitSelectionMode() {
        withAnimation(.developPanelSpring) {
            isSelectionMode = false
            selectedIDs.removeAll()
        }
    }

    private func toggleSelection(for id: UUID) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func summaryMessage(_ summary: BatchExportSummary) -> String {
        var lines: [String] = []
        if summary.cancelled {
            lines.append("已成功导出 \(summary.succeededCount) 项，其余已取消。")
        } else {
            lines.append("成功 \(summary.succeededCount) 项，失败 \(summary.failedCount) 项。")
        }
        if !summary.errorNotes.isEmpty {
            lines.append(summary.errorNotes.prefix(3).joined(separator: "\n"))
        }
        return lines.joined(separator: "\n\n")
    }
}

// MARK: - Export Hub Adaptive Media Card

private struct ExportMediaCardView: View {
    let item: MediaBinItem
    let thumbnail: UIImage?
    let isEdited: Bool
    let density: MediaBinColumnDensity
    let isSelectionMode: Bool
    let isMultiSelected: Bool
    let formattedDate: String
    let onTap: () -> Void
    let onLongPress: () -> Void

    private var isDisabledInSelection: Bool {
        isSelectionMode && item.availability == .missing
    }

    var body: some View {
        Group {
            if density == .four {
                compactSquareCard
            } else {
                standardOrLargeCard
            }
        }
        .opacity(isDisabledInSelection ? 0.42 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture {
            onTap()
        }
        .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 16) {
            onLongPress()
        }
    }

    private var compactSquareCard: some View {
        VeyoTheme.canvas
            .aspectRatio(1.0, contentMode: .fit)
            .overlay {
                thumbnailContent
            }
            .overlay {
                VStack {
                    HStack(spacing: 2) {
                        if isEdited {
                            Text("已调色")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(VeyoTheme.onActivePill)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(VeyoTheme.activePill, in: Capsule())
                        } else if let badge = compactBadge {
                            Text(badge)
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(badgeBackground.opacity(0.85), in: Capsule())
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        if isSelectionMode && item.availability == .available {
                            selectionIndicator(size: 18)
                        } else if item.availability == .missing {
                            Circle()
                                .fill(VeyoTheme.warningAmber)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(VeyoTheme.canvas, lineWidth: 1))
                        }
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        if item.assetType == .video {
                            Image(systemName: "play.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .padding(3)
                                .background(VeyoTheme.canvas.opacity(0.72), in: Circle())
                        }
                        Spacer(minLength: 2)
                        if item.rating > 0 {
                            Text("★\(item.rating)")
                                .font(.system(size: 8, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(VeyoTheme.ratingStar)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(VeyoTheme.canvas.opacity(0.82), in: Capsule())
                        }
                    }
                }
                .padding(4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(cardStrokeColor, lineWidth: isMultiSelected ? 2 : 1)
            )
    }

    private var standardOrLargeCard: some View {
        let isLarge = density == .one
        let corner: CGFloat = isLarge ? 12 : 10

        return VStack(alignment: .leading, spacing: isLarge ? 8 : 6) {
            VeyoTheme.canvas
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    thumbnailContent
                }
                .overlay {
                    VStack {
                        HStack(spacing: 4) {
                            if isEdited {
                                Text("已调色")
                                    .font(.system(size: isLarge ? 10 : 9, weight: .bold))
                                    .foregroundStyle(VeyoTheme.onActivePill)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(VeyoTheme.activePill, in: Capsule())
                            }

                            if item.assetType == .photo {
                                Text(item.photoFormatBadge ?? "PHOTO")
                                    .font(.system(size: isLarge ? 10 : 9, weight: .bold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(VeyoTheme.canvas.opacity(0.8), in: Capsule())
                            } else if let badge = item.metadata?.compactBadgeText {
                                Text(badge)
                                    .font(.system(size: isLarge ? 10 : 9, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(VeyoTheme.canvas.opacity(0.8), in: Capsule())
                            }

                            Spacer()

                            if isSelectionMode && item.availability == .available {
                                selectionIndicator(size: isLarge ? 24 : 20)
                            } else if item.availability == .missing {
                                Text("离线")
                                    .font(.system(size: isLarge ? 10 : 9, weight: .bold))
                                    .foregroundStyle(VeyoTheme.onAccent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(VeyoTheme.warningAmber, in: Capsule())
                            }
                        }
                        Spacer()
                        HStack {
                            Spacer()
                            if let dur = item.metadata?.durationSeconds, dur > 0 {
                                Text(VideoClipMetadata.formatDuration(dur))
                                    .font(.system(size: isLarge ? 11 : 10, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(VeyoTheme.canvas.opacity(0.8), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }
                    }
                    .padding(isLarge ? 8 : 6)
                }
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))

            VStack(alignment: .leading, spacing: isLarge ? 5 : 3) {
                Text(item.filename)
                    .font(isLarge ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(isLarge ? 2 : 1)
                    .truncationMode(.middle)

                HStack {
                    Text(formattedDate)
                        .font(.system(size: isLarge ? 11 : 10))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                    if item.rating > 0 {
                        Text("★ \(item.rating)")
                            .font(.system(size: isLarge ? 11 : 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.ratingStar)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(isLarge ? 10 : 8)
        .background(
            isMultiSelected ? VeyoTheme.controlSurface.opacity(0.55) : VeyoTheme.surface,
            in: RoundedRectangle(cornerRadius: isLarge ? 14 : 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: isLarge ? 14 : 12, style: .continuous)
                .stroke(cardStrokeColor, lineWidth: isMultiSelected ? 2 : 1)
        )
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        if let thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .opacity(item.availability == .missing ? 0.45 : 1.0)
        } else if item.containerKind == .canonCRM {
            VStack(spacing: 4) {
                Image(systemName: "camera.aperture")
                    .font(density == .four ? .body : .title2)
                    .foregroundStyle(VeyoTheme.accent)
                if density != .four {
                    Text(".CRM RAW")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }
            .opacity(item.availability == .missing ? 0.45 : 1.0)
        } else {
            ProgressView()
                .tint(VeyoTheme.textMuted)
        }
    }

    private func selectionIndicator(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(isMultiSelected ? VeyoTheme.accent : VeyoTheme.canvas.opacity(0.65))
                .frame(width: size, height: size)
                .overlay(
                    Circle().stroke(isMultiSelected ? VeyoTheme.textPrimary : VeyoTheme.textSecondary.opacity(0.75), lineWidth: 1.5)
                )
            if isMultiSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(VeyoTheme.onAccent)
            }
        }
    }

    private var compactBadge: String? {
        if item.assetType == .photo {
            return item.photoFormatBadge ?? "IMG"
        }
        if item.containerKind == .canonCRM {
            return "CRM"
        }
        let ext = item.url.pathExtension.uppercased()
        return ext.isEmpty ? "VID" : ext
    }

    private var badgeBackground: Color {
        VeyoTheme.canvas
    }

    private var cardStrokeColor: Color {
        if isMultiSelected {
            return VeyoTheme.accent
        }
        if item.availability == .missing {
            return VeyoTheme.warningAmber.opacity(0.75)
        }
        return VeyoTheme.border
    }
}
