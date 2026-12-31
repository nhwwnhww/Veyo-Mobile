import SwiftUI
import UIKit
import VeyoMobileCore

enum MediaBinColumnDensity: Int, CaseIterable, Identifiable {
    case one = 1
    case two = 2
    case four = 4

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .one: return "1列"
        case .two: return "2列"
        case .four: return "4列"
        }
    }
}

struct MediaBinView: View {
    @Bindable var viewModel: DarkroomViewModel
    let onImportFolderOrFiles: () -> Void
    let onImportPhotos: () -> Void
    let onRelinkFolder: () -> Void

    @AppStorage("veyo.mediaBin.columnDensity") private var columnDensityRaw: Int = MediaBinColumnDensity.two.rawValue
    @State private var isSelectionMode = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var isShowingBatchDeleteDialog = false
    @State private var isShowingBatchDownloadDialog = false
    @State private var isPerformingBatchDelete = false
    @State private var quickTrimSource: QuickVideoTrimSource?

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    private var columnDensity: MediaBinColumnDensity {
        MediaBinColumnDensity(rawValue: columnDensityRaw) ?? .two
    }

    private var gridColumns: [GridItem] {
        let spacing: CGFloat = (columnDensity == .four) ? 4 : 10
        return Array(
            repeating: GridItem(.flexible(), spacing: spacing),
            count: columnDensity.rawValue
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

    private var visibleItemIDs: Set<UUID> {
        Set(viewModel.filteredAndSortedItems.map(\.id))
    }

    private var areAllVisibleSelected: Bool {
        let visible = visibleItemIDs
        return !visible.isEmpty && visible.isSubset(of: selectedIDs)
    }

    var body: some View {
        VStack(spacing: 10) {
            if !viewModel.mediaItems.isEmpty {
                if isSelectionMode {
                    multiSelectHeaderBar
                        .padding(.horizontal, 14)
                } else {
                    filterAndSortToolbar
                        .padding(.horizontal, 14)
                }
            }

            if let personName = viewModel.activePersonFilterName {
                activePersonFilterBanner(personName: personName)
                    .padding(.horizontal, 14)
            }

            if viewModel.isPortraitQuickPickActive {
                portraitQuickPickBanner
                    .padding(.horizontal, 14)
            }

            if viewModel.mediaItems.isEmpty {
                emptyMediaBinView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.filteredAndSortedItems.isEmpty {
                filteredEmptyView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: gridVerticalSpacing) {
                        ForEach(viewModel.filteredAndSortedItems) { item in
                            MediaBinCardView(
                                item: item,
                                thumbnail: viewModel.thumbnails[item.id],
                                isSelected: viewModel.selectedClipID == item.id,
                                density: columnDensity,
                                isSelectionMode: isSelectionMode,
                                isMultiSelected: selectedIDs.contains(item.id),
                                formattedDate: Self.dateFormatter.string(from: item.captureDate),
                                onTap: {
                                    if isSelectionMode {
                                        toggleSelection(for: item.id)
                                    } else {
                                        Task {
                                            await viewModel.selectAndDevelop(item: item)
                                        }
                                    }
                                },
                                onLongPress: {
                                    enterSelectionMode(selecting: item.id)
                                },
                                onSetRating: { newRating in
                                    viewModel.setRating(newRating, for: item.id)
                                },
                                onQuickTrim: (item.assetType == .video && item.availability == .available && item.containerKind != .canonCRM)
                                    ? {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        quickTrimSource = .projectItem(item)
                                    }
                                    : nil
                            )
                        }
                    }
                    .padding(.horizontal, gridHorizontalPadding)
                    .padding(.bottom, isSelectionMode ? 12 : 16)
                }
                .refreshable {
                    await viewModel.refreshMediaBinAvailability()
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelectionMode {
                multiSelectBottomActionBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if viewModel.isBatchDownloadingToPhotos {
                batchDownloadProgressOverlay
            }
        }
        .confirmationDialog(
            "删除所选 \(selectedIDs.count) 个素材",
            isPresented: $isShowingBatchDeleteDialog,
            titleVisibility: .visible
        ) {
            Button("仅从相册移除（保留原档）") {
                performBatchDelete(deleteOriginals: false)
            }
            Button("同时删除原始档案", role: .destructive) {
                performBatchDelete(deleteOriginals: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选择「同时删除原始档案」会移除磁碟/读卡器上的文件，或在相册中移至最近删除。")
        }
        .confirmationDialog(
            "将所选 \(selectedDownloadablePhotoIDs.count) 张照片存到系统「照片」",
            isPresented: $isShowingBatchDownloadDialog,
            titleVisibility: .visible
        ) {
            Button("下载到「照片」（保留原文件）") {
                performBatchDownloadToPhotos(deleteOriginals: false)
            }
            Button("下载到「照片」并删除原文件", role: .destructive) {
                performBatchDownloadToPhotos(deleteOriginals: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("照片将按原图格式归入 iOS 系统「照片」。若选择下载并删除，仅在确认保存成功后才会删除原文件。")
        }
        .onChange(of: viewModel.activeProject?.id) { _, _ in
            exitSelectionMode()
        }
        .onChange(of: viewModel.mediaItems.map(\.id)) { _, validIDs in
            let validSet = Set(validIDs)
            selectedIDs = selectedIDs.intersection(validSet)
            if validIDs.isEmpty && isSelectionMode {
                exitSelectionMode()
            }
        }
        .fullScreenCover(item: $quickTrimSource) { source in
            QuickVideoHighlightTrimSheet(source: source, viewModel: viewModel) { _ in }
        }
    }

    // MARK: - Toolbars

    private var portraitQuickPickBanner: some View {
        let count = viewModel.filteredAndSortedItems.count
        let totalPhotos = viewModel.totalPhotoCount
        let loadedPortraitThumbs = viewModel.portraitThumbnailsLoadedCount
        let totalPortraits = viewModel.portraitQuickPickDetectedIDs.count
        let isThumbLoading = totalPortraits > 0 && loadedPortraitThumbs < totalPortraits

        return VStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "person.crop.rectangle.stack.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.accent)

                if viewModel.isPortraitQuickPickScanning {
                    Text("人像特挑中 \(viewModel.portraitQuickPickScannedCount)/\(viewModel.portraitQuickPickTotalCount) · 已挑 \(count) 张")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)
                } else {
                    Text("人像特挑：共 \(count) 张人像")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.setPortraitQuickPickIncludeBackView(!viewModel.portraitQuickPickIncludeBackView)
                } label: {
                    Text(viewModel.portraitQuickPickIncludeBackView ? "含背影 ✓" : "含背影")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(viewModel.portraitQuickPickIncludeBackView ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            viewModel.portraitQuickPickIncludeBackView ? VeyoTheme.accent : VeyoTheme.controlSurface,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                if let first = viewModel.filteredAndSortedItems.first {
                    Button {
                        Task {
                            await viewModel.selectAndDevelop(item: first)
                        }
                    } label: {
                        Text("仅修人像")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    viewModel.clearPortraitQuickPick()
                } label: {
                    Text("退出")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Attached Import Strip: 已导入 + 正在导入 + 未来自动特挑导入入口
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    if viewModel.isAnyImportInProgress {
                        HStack(spacing: 4) {
                            ProgressView()
                                .scaleEffect(0.6)
                                .tint(VeyoTheme.accent)
                            Text("正在导入…")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(VeyoTheme.accent)
                    }

                    Text("已导入 \(totalPhotos) 张 · 新导入自动特挑")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isThumbLoading {
                        Text("优先出图 \(loadedPortraitThumbs)/\(totalPortraits)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.accent)
                    }

                    Button(action: onImportPhotos) {
                        Label("相册", systemImage: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onImportFolderOrFiles) {
                        Label("读卡器", systemImage: "folder.badge.plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.isPortraitQuickPickScanning && viewModel.portraitQuickPickTotalCount > 0 {
                    ProgressView(
                        value: Double(viewModel.portraitQuickPickScannedCount),
                        total: Double(viewModel.portraitQuickPickTotalCount)
                    )
                    .tint(VeyoTheme.accent)
                } else if isThumbLoading {
                    ProgressView(
                        value: Double(loadedPortraitThumbs),
                        total: Double(totalPortraits)
                    )
                    .tint(VeyoTheme.accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(VeyoTheme.canvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.accent.opacity(0.6), lineWidth: 1)
        )
    }

    private func activePersonFilterBanner(personName: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(VeyoTheme.accent)
            Text("人物筛选：\(personName)（\(viewModel.filteredAndSortedItems.count) 张）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
                .lineLimit(1)
            Spacer()
            if let first = viewModel.filteredAndSortedItems.first {
                Button {
                    Task {
                        await viewModel.selectAndDevelop(item: first)
                    }
                } label: {
                    Text("去调色")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Button {
                viewModel.clearPersonFilter()
            } label: {
                Text("清除")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.accent.opacity(0.6), lineWidth: 1)
        )
    }

    private var multiSelectHeaderBar: some View {
        HStack(spacing: 10) {
            Text("已选 \(selectedIDs.count) 项")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)

            Spacer()

            Button {
                if areAllVisibleSelected {
                    selectedIDs.subtract(visibleItemIDs)
                } else {
                    selectedIDs.formUnion(visibleItemIDs)
                }
            } label: {
                Text(areAllVisibleSelected ? "取消全选" : "全选")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                exitSelectionMode()
            } label: {
                Text("完成")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var filterAndSortToolbar: some View {
        VStack(spacing: 8) {
            // Media type filter strip [ 全部 | 照片 | 影片 ] + Relink action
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
                            .background(
                                active ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.mediaItems.contains(where: { $0.assetType == .photo }) {
                    let active = viewModel.isPortraitQuickPickActive
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.togglePortraitQuickPick()
                    } label: {
                        HStack(spacing: 4) {
                            if viewModel.isPortraitQuickPickScanning {
                                ProgressView()
                                    .scaleEffect(0.6)
                                    .tint(VeyoTheme.onAccent)
                            } else {
                                Image(systemName: "person.crop.rectangle.stack")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text(
                                viewModel.isPortraitQuickPickScanning && viewModel.portraitQuickPickTotalCount > 0
                                    ? "人像 \(viewModel.portraitQuickPickScannedCount)/\(viewModel.portraitQuickPickTotalCount)"
                                    : "人像特挑"
                            )
                            .monospacedDigit()
                            .lineLimit(1)
                        }
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            active ? VeyoTheme.accent : VeyoTheme.controlSurface,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(active ? Color.clear : VeyoTheme.accent.opacity(0.45), lineWidth: 1)
                        )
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

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isSelectionMode = true
                    }
                } label: {
                    Label("选择", systemImage: "checkmark.circle")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Availability filter strip [ 全部 | 在線 | 離線 ] + [ 1列 | 2列 | 4列 ] density switcher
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
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                columnDensityRaw = density.rawValue
                            }
                        } label: {
                            Text(density.label)
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    selected ? VeyoTheme.activePill : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            }

            // Rating filter row + Sort controls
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
                }

                Spacer()

                // Sort controls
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
                                .background(
                                    active ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                    in: Capsule()
                                )
                        }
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
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
        }
    }

    // MARK: - Bottom Multi-Select Action Bar

    private var multiSelectBottomActionBar: some View {
        let canBatchInsertToTimeline = viewModel.activeProjectWorkflowMode != .photo
        let timelineInsertableIDs = selectedTimelineInsertableIDs
        let downloadablePhotoCount = selectedDownloadablePhotoIDs.count
        let isBusy = isPerformingBatchDelete || viewModel.isBatchDownloadingToPhotos

        return HStack(spacing: 6) {
            Menu {
                ForEach((1...5).reversed(), id: \.self) { stars in
                    Button {
                        viewModel.setRating(stars, for: selectedIDs)
                    } label: {
                        Label(String(repeating: "★", count: stars) + "（\(stars) 星）", systemImage: "star.fill")
                    }
                }
                Divider()
                Button {
                    viewModel.setRating(0, for: selectedIDs)
                } label: {
                    Label("清除评分 (0 星)", systemImage: "star.slash")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .foregroundStyle(selectedIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.ratingStar)
                    Text("评分")
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(selectedIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .disabled(selectedIDs.isEmpty || isBusy)

            Menu {
                if selectedIDs.count == 1, let singleID = selectedIDs.first {
                    Button {
                        viewModel.copyGradeFromMediaItem(id: singleID)
                    } label: {
                        Label("复制调色", systemImage: "doc.on.doc")
                    }
                }
                Button {
                    viewModel.pasteGradeToMediaItems(selectedIDs)
                } label: {
                    Label("粘贴调色到所选 (\(selectedIDs.count))", systemImage: "doc.on.clipboard")
                }
                .disabled(!viewModel.canPasteGrade(to: selectedIDs))
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(selectedIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.accent)
                    Text("调色")
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(selectedIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .disabled(selectedIDs.isEmpty || isBusy || (selectedIDs.count > 1 && !viewModel.canPasteGrade(to: selectedIDs)))

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                isShowingBatchDownloadDialog = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.down")
                    Text("存照片")
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(downloadablePhotoCount == 0 ? VeyoTheme.textMuted : VeyoTheme.onAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    downloadablePhotoCount == 0 ? VeyoTheme.accent.opacity(0.28) : VeyoTheme.accent,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(downloadablePhotoCount == 0 || isBusy)

            if canBatchInsertToTimeline {
                Button {
                    performBatchInsertToTimeline()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.rectangle.on.rectangle")
                        Text("时间轴")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(timelineInsertableIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(timelineInsertableIDs.isEmpty || isBusy)
            }

            Button {
                isShowingBatchDeleteDialog = true
            } label: {
                HStack(spacing: 4) {
                    if isPerformingBatchDelete {
                        ProgressView()
                            .tint(VeyoTheme.textPrimary)
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text(selectedIDs.isEmpty ? "删除" : "删除 (\(selectedIDs.count))")
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(selectedIDs.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    selectedIDs.isEmpty ? VeyoTheme.destructive.opacity(0.28) : VeyoTheme.destructive,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty || isBusy)
        }
        .padding(10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var selectedDownloadablePhotoIDs: Set<UUID> {
        Set(viewModel.filteredAndSortedItems.compactMap { item in
            guard selectedIDs.contains(item.id), item.assetType == .photo, item.availability == .available else {
                return nil
            }
            return item.id
        })
    }

    private func performBatchDownloadToPhotos(deleteOriginals: Bool) {
        let targetIDs = selectedDownloadablePhotoIDs
        guard !targetIDs.isEmpty else { return }
        viewModel.batchDownloadPhotosToLibrary(
            ids: targetIDs,
            deleteOriginalsAfterDownload: deleteOriginals
        ) {
            exitSelectionMode()
        }
    }

    private var batchDownloadProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Label("正在保存到系统「照片」", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Spacer()
                    Text("\(viewModel.batchDownloadCurrentIndex) / \(viewModel.batchDownloadTotalCount)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                }
                ProgressView(value: viewModel.batchDownloadOverallProgress)
                    .tint(VeyoTheme.accent)
                if !viewModel.batchDownloadCurrentFilename.isEmpty {
                    Text(viewModel.batchDownloadCurrentFilename)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("取消下载") {
                    viewModel.cancelBatchDownloadToPhotos()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.destructive)
                .padding(.top, 2)
            }
            .padding(16)
            .frame(maxWidth: 300)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
        }
    }

    private var selectedTimelineInsertableIDs: [UUID] {
        viewModel.filteredAndSortedItems.compactMap { item in
            guard selectedIDs.contains(item.id), (item.assetType == .photo || item.containerKind != .canonCRM) else {
                return nil
            }
            return item.id
        }
    }

    private func performBatchInsertToTimeline() {
        let orderedIDs = selectedTimelineInsertableIDs
        guard !orderedIDs.isEmpty else { return }
        viewModel.appendMediaItemsToWorkspace(orderedIDs, showConfirmationToast: true)
        exitSelectionMode()
    }

    // MARK: - Selection Helpers

    private func enterSelectionMode(selecting id: UUID) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.easeInOut(duration: 0.16)) {
            isSelectionMode = true
            selectedIDs.insert(id)
        }
    }

    private func toggleSelection(for id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func exitSelectionMode() {
        withAnimation(.easeInOut(duration: 0.16)) {
            isSelectionMode = false
            selectedIDs.removeAll()
        }
    }

    private func performBatchDelete(deleteOriginals: Bool) {
        let targetIDs = selectedIDs
        guard !targetIDs.isEmpty else { return }
        isPerformingBatchDelete = true
        Task {
            await viewModel.removeItemsFromProject(ids: targetIDs, deleteOriginalFiles: deleteOriginals)
            isPerformingBatchDelete = false
            exitSelectionMode()
        }
    }

    // MARK: - Empty States

    private var emptyMediaBinView: some View {
        VStack(spacing: 16) {
            Image("VeyoLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(spacing: 6) {
                Text("微影 · Veyo Mobile")
                    .font(.headline)
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("支持导入整个 USB-C 读卡器文件夹、单张 RAW/照片或视频\n原地零拷贝直读 CR3 / DNG / HEIC / 4K 10-bit / .CRM")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button(action: onImportFolderOrFiles) {
                    Label("导入文件夹 / 素材", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)

                Button(action: onImportPhotos) {
                    Label("相册", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(VeyoTheme.controlSurface)
            }
        }
        .padding(24)
    }

    private var filteredEmptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 36))
                .foregroundStyle(VeyoTheme.textMuted)
            Text("当前筛选条件下暂无匹配素材")
                .font(.subheadline)
                .foregroundStyle(VeyoTheme.textSecondary)
            Button("清除筛选") {
                viewModel.filterState.mediaTypeFilter = .all
                viewModel.filterState.availabilityFilter = .all
                viewModel.filterState.ratingFilter = nil
                viewModel.clearPersonFilter()
                viewModel.clearPortraitQuickPick()
            }
            .buttonStyle(.bordered)
            .tint(VeyoTheme.accent)
        }
    }
}

// MARK: - Adaptive Density Media Card

private struct MediaBinCardView: View {
    let item: MediaBinItem
    let thumbnail: UIImage?
    let isSelected: Bool
    let density: MediaBinColumnDensity
    let isSelectionMode: Bool
    let isMultiSelected: Bool
    let formattedDate: String
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onSetRating: (Int) -> Void
    let onQuickTrim: (() -> Void)?

    var body: some View {
        Group {
            if density == .four {
                compactSquareCard
            } else {
                standardOrLargeCard
            }
        }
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
                        if let badge = compactBadge {
                            Text(badge)
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(badgeBackground.opacity(0.85), in: Capsule())
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        if isSelectionMode {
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
                    .stroke(cardStrokeColor, lineWidth: cardStrokeWidth)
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
                        HStack {
                            if item.assetType == .photo {
                                let badge = item.photoFormatBadge ?? "PHOTO"
                                Text(badge)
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
                            if isSelectionMode {
                                selectionIndicator(size: isLarge ? 24 : 20)
                            } else if item.availability == .missing {
                                Text("離線 Missing")
                                    .font(.system(size: isLarge ? 10 : 9, weight: .bold))
                                    .foregroundStyle(VeyoTheme.onAccent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(VeyoTheme.warningAmber, in: Capsule())
                            }
                        }
                        Spacer()
                        HStack {
                            if !isSelectionMode, let onQuickTrim {
                                Button(action: onQuickTrim) {
                                    Label("快剪", systemImage: "scissors")
                                        .font(.system(size: isLarge ? 10 : 9, weight: .bold))
                                        .foregroundStyle(VeyoTheme.onAccent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(VeyoTheme.accent.opacity(0.92), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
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
                    if let sizeStr = item.fileSizeBytes.map({ ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }) {
                        Text(sizeStr)
                            .font(.system(size: isLarge ? 11 : 10))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.textSecondary.opacity(0.8))
                    }
                }

                // Interactive 0-5 Star Rating (pass-through when in multi-select mode)
                HStack(spacing: isLarge ? 6 : 3) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            onSetRating(item.rating == star ? 0 : star)
                        } label: {
                            Image(systemName: item.rating >= star ? "star.fill" : "star")
                                .font(.system(size: isLarge ? 15 : 12))
                                .foregroundStyle(item.rating >= star ? VeyoTheme.ratingStar : VeyoTheme.textMuted)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .allowsHitTesting(!isSelectionMode)
            }
            .padding(.horizontal, 2)
        }
        .padding(isLarge ? 10 : 8)
        .background(
            (isMultiSelected || isSelected) ? VeyoTheme.controlSurface.opacity(0.55) : VeyoTheme.surface,
            in: RoundedRectangle(cornerRadius: isLarge ? 14 : 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: isLarge ? 14 : 12, style: .continuous)
                .stroke(cardStrokeColor, lineWidth: cardStrokeWidth)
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

    private var cardStrokeWidth: CGFloat {
        if isMultiSelected { return 2 }
        if isSelected { return 1.5 }
        return 1
    }

    private var cardStrokeColor: Color {
        if isMultiSelected {
            return VeyoTheme.accent
        }
        if item.availability == .missing {
            return VeyoTheme.warningAmber.opacity(0.75)
        }
        if isSelected {
            return VeyoTheme.accent.opacity(0.8)
        }
        return VeyoTheme.border
    }
}
