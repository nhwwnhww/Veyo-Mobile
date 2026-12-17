import SwiftUI
import UIKit
import VeyoMobileCore

private enum MediaBinColumnDensity: Int, CaseIterable, Identifiable {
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
    @State private var isPerformingBatchDelete = false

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
                                }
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
        .confirmationDialog(
            "删除所选 \(selectedIDs.count) 个素材",
            isPresented: $isShowingBatchDeleteDialog,
            titleVisibility: .visible
        ) {
            Button("仅从项目移除（保留原档）") {
                performBatchDelete(deleteOriginals: false)
            }
            Button("同时删除原始档案", role: .destructive) {
                performBatchDelete(deleteOriginals: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选择「同时删除原始档案」会移除磁碟/读卡器上的文件，或在相册中移至最近删除。")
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
    }

    // MARK: - Toolbars

    private var multiSelectHeaderBar: some View {
        HStack(spacing: 10) {
            Text("已选 \(selectedIDs.count) 项")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)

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
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                exitSelectionMode()
            } label: {
                Text("完成")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.96, green: 0.56, blue: 0.22), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                            .foregroundStyle(active ? .black : .white.opacity(0.78))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                active ? Color.white : Color.white.opacity(0.08),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if viewModel.missingItemCount > 0 {
                    Button(action: onRelinkFolder) {
                        Label("重新定位", systemImage: "link.badge.plus")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.75), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Availability filter strip [ 全部 | 在線 | 離線 ] + [ 1列 | 2列 | 4列 ] density switcher
            HStack(spacing: 6) {
                ForEach(MediaAvailabilityFilter.allCases) { filter in
                    let active = viewModel.filterState.availabilityFilter == filter
                    let label = (filter == .missing && viewModel.missingItemCount > 0)
                        ? "\(filter.displayName) (\(viewModel.missingItemCount))"
                        : filter.displayName
                    Button {
                        viewModel.filterState.availabilityFilter = filter
                    } label: {
                        Text(label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(active ? .black : (filter == .missing && viewModel.missingItemCount > 0 ? Color.red.opacity(0.95) : .white.opacity(0.78)))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                active ? (filter == .missing ? Color.red.opacity(0.9) : Color(red: 0.96, green: 0.56, blue: 0.22)) : Color.white.opacity(0.08),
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
                                .foregroundStyle(selected ? .black : .white.opacity(0.75))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    selected ? Color.white : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.08), in: Capsule())
            }

            // Rating filter row + Sort controls
            HStack(spacing: 8) {
                Button {
                    viewModel.toggleFilterComparison()
                } label: {
                    Text(viewModel.filterState.comparison.symbol)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                HStack(spacing: 4) {
                    ForEach(1...5, id: \.self) { star in
                        let isHighlighted = (viewModel.filterState.ratingFilter ?? 0) >= star
                        Button {
                            viewModel.toggleRatingFilter(star)
                        } label: {
                            Image(systemName: isHighlighted ? "star.fill" : "star")
                                .font(.system(size: 13))
                                .foregroundStyle(isHighlighted ? Color(red: 0.96, green: 0.56, blue: 0.22) : .white.opacity(0.45))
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
                            .foregroundStyle(.white.opacity(0.6))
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
                                .foregroundStyle(active ? .black : .white.opacity(0.75))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    active ? Color(red: 0.96, green: 0.56, blue: 0.22) : Color.white.opacity(0.08),
                                    in: Capsule()
                                )
                        }
                    }

                    Button {
                        viewModel.toggleSortDirection()
                    } label: {
                        Image(systemName: viewModel.filterState.ascending ? "arrow.up" : "arrow.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(0.1), in: Circle())
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: - Bottom Multi-Select Action Bar

    private var multiSelectBottomActionBar: some View {
        HStack(spacing: 12) {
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
                HStack(spacing: 6) {
                    Image(systemName: "star.fill")
                    Text("批量评分")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selectedIDs.isEmpty ? .white.opacity(0.35) : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .disabled(selectedIDs.isEmpty || isPerformingBatchDelete)

            Button {
                isShowingBatchDeleteDialog = true
            } label: {
                HStack(spacing: 6) {
                    if isPerformingBatchDelete {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text(selectedIDs.isEmpty ? "删除" : "删除 (\(selectedIDs.count))")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    selectedIDs.isEmpty ? Color.red.opacity(0.3) : Color.red.opacity(0.86),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty || isPerformingBatchDelete)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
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
                .shadow(color: .black.opacity(0.4), radius: 10, y: 4)

            VStack(spacing: 6) {
                Text("微影 · Veyo Mobile")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("支持导入整个 USB-C 读卡器文件夹、单张 RAW/照片或视频\n原地零拷贝直读 CR3 / DNG / HEIC / 4K 10-bit / .CRM")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button(action: onImportFolderOrFiles) {
                    Label("导入文件夹 / 素材", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.92, green: 0.42, blue: 0.16))

                Button(action: onImportPhotos) {
                    Label("相册", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.85))
            }
        }
        .padding(24)
    }

    private var filteredEmptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 36))
                .foregroundStyle(.white.opacity(0.45))
            Text("当前筛选条件下暂无匹配素材")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
            Button("清除筛选") {
                viewModel.filterState.mediaTypeFilter = .all
                viewModel.filterState.availabilityFilter = .all
                viewModel.filterState.ratingFilter = nil
            }
            .buttonStyle(.bordered)
            .tint(.orange)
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

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.22)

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
        Color.black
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
                                .foregroundStyle(.white)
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
                                .fill(Color.red)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(.black.opacity(0.7), lineWidth: 1))
                        }
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        if item.assetType == .video {
                            Image(systemName: "play.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(3)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        Spacer(minLength: 2)
                        if item.rating > 0 {
                            Text("★\(item.rating)")
                                .font(.system(size: 8, weight: .bold, design: .rounded))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(.black.opacity(0.75), in: Capsule())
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
            Color.black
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
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(red: 0.22, green: 0.48, blue: 0.85).opacity(0.85), in: Capsule())
                            } else if let badge = item.metadata?.compactBadgeText {
                                Text(badge)
                                    .font(.system(size: isLarge ? 10 : 9, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.72), in: Capsule())
                            }
                            Spacer()
                            if isSelectionMode {
                                selectionIndicator(size: isLarge ? 24 : 20)
                            } else if item.availability == .missing {
                                Text("離線 Missing")
                                    .font(.system(size: isLarge ? 10 : 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.red.opacity(0.88), in: Capsule())
                            }
                        }
                        Spacer()
                        HStack {
                            Spacer()
                            if let dur = item.metadata?.durationSeconds, dur > 0 {
                                Text(VideoClipMetadata.formatDuration(dur))
                                    .font(.system(size: isLarge ? 11 : 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }
                    }
                    .padding(isLarge ? 8 : 6)
                }
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))

            VStack(alignment: .leading, spacing: isLarge ? 5 : 3) {
                Text(item.filename)
                    .font(isLarge ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(isLarge ? 2 : 1)
                    .truncationMode(.middle)

                HStack {
                    Text(formattedDate)
                        .font(.system(size: isLarge ? 11 : 10))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    if let sizeStr = item.fileSizeBytes.map({ ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }) {
                        Text(sizeStr)
                            .font(.system(size: isLarge ? 11 : 10))
                            .foregroundStyle(.white.opacity(0.5))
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
                                .foregroundStyle(item.rating >= star ? accent : .white.opacity(0.32))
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
            Color.white.opacity(isMultiSelected || isSelected ? 0.10 : 0.05),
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
                    .foregroundStyle(.orange)
                if density != .four {
                    Text(".CRM RAW")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .opacity(item.availability == .missing ? 0.45 : 1.0)
        } else {
            ProgressView()
                .tint(.white.opacity(0.5))
        }
    }

    private func selectionIndicator(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(isMultiSelected ? accent : Color.black.opacity(0.55))
                .frame(width: size, height: size)
                .overlay(
                    Circle().stroke(isMultiSelected ? Color.white : Color.white.opacity(0.75), lineWidth: 1.5)
                )
            if isMultiSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(.black)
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
        item.assetType == .photo ? Color(red: 0.22, green: 0.48, blue: 0.85) : Color.black
    }

    private var cardStrokeColor: Color {
        if isMultiSelected {
            return accent
        }
        if item.availability == .missing {
            return Color.red.opacity(0.7)
        }
        if isSelected {
            return accent.opacity(0.75)
        }
        return Color.white.opacity(0.06)
    }
}
