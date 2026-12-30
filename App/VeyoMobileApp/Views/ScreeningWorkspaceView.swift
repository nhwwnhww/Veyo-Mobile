import AVFoundation
import AVKit
import SwiftUI
import VeyoMobileCore

private enum ScreeningMediaMode: String, CaseIterable, Identifiable {
    case photo
    case video

    var id: String { rawValue }
    var title: String {
        switch self {
        case .photo: "照片选片"
        case .video: "视频高光"
        }
    }
}

/// Phase 3 Dedicated Screening Workspace (`Screening → Media Bin → Develop → Export`):
/// - Photo Screening: full-bleed single-photo swipe (`TabView.page`) + right-middle floating thumb bar
///   + AI Smart Filter shortcut + 2-tier delete (Remove from Project / Delete Original File).
/// - Video Screening: live `AVPlayer` review + multi-segment Highlight In/Out marking
///   + ±15s safety-handle visualization + 3-tier cleanup (Remove / Keep Highlights ±15s Lossless Slim / Delete Source).
struct ScreeningWorkspaceView: View {
    @Bindable var viewModel: DarkroomViewModel
    let onOpenSmartFilter: () -> Void
    let onImportFiles: () -> Void
    let onImportPhotos: () -> Void

    @State private var mediaMode: ScreeningMediaMode = .photo

    private var photoItems: [MediaBinItem] {
        viewModel.mediaItems.filter { $0.assetType == .photo }
    }

    private var videoItems: [MediaBinItem] {
        viewModel.mediaItems.filter { $0.assetType == .video }
    }

    private var hasBothMediaTypes: Bool {
        !photoItems.isEmpty && !videoItems.isEmpty
    }

    var body: some View {
        GeometryReader { proxy in
            let isLandscape = proxy.size.width > proxy.size.height
            VStack(spacing: isLandscape ? 0 : 8) {
                if hasBothMediaTypes && !isLandscape {
                    Picker("选片类型", selection: $mediaMode) {
                        ForEach(ScreeningMediaMode.allCases) { mode in
                            Text("\(mode.title) (\(mode == .photo ? photoItems.count : videoItems.count))")
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 14)
                }

                if viewModel.mediaItems.isEmpty {
                    emptyScreeningPrompt
                } else if effectiveMode == .photo {
                    PhotoScreeningDeckView(
                        viewModel: viewModel,
                        items: photoItems,
                        isLandscape: isLandscape,
                        onOpenSmartFilter: onOpenSmartFilter
                    )
                } else {
                    VideoScreeningDeckView(
                        viewModel: viewModel,
                        items: videoItems
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if viewModel.activeProjectWorkflowMode == .video && !videoItems.isEmpty {
                mediaMode = .video
            } else if !photoItems.isEmpty {
                mediaMode = .photo
            } else if !videoItems.isEmpty {
                mediaMode = .video
            }
        }
        .overlay {
            if viewModel.isSlimmingVideoHighlights {
                ZStack {
                    VeyoTheme.canvas.opacity(0.75).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(VeyoTheme.accent)
                            .scaleEffect(1.2)
                        Text(viewModel.videoSlimmingProgressText ?? "正在无损保留高光片段…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("采用无损直通封装（零重编码），校验完成后才会删除原大视频。")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(22)
                    .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
                    .padding(.horizontal, 28)
                }
            }
        }
    }

    private var effectiveMode: ScreeningMediaMode {
        if hasBothMediaTypes { return mediaMode }
        return !photoItems.isEmpty ? .photo : .video
    }

    private var emptyScreeningPrompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.checkmark")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(VeyoTheme.accent)
            Text("当前相册暂无待选素材")
                .font(.headline)
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("导入照片或视频后，可在此极速单张滑动选片，或对长视频标记多段高光并无损瘦身。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button(action: onImportPhotos) {
                    Label("系统相册", systemImage: "photo.on.rectangle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                Button(action: onImportFiles) {
                    Label("文件 / 读卡器", systemImage: "folder.badge.plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(VeyoTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 1. Photo Screening Deck (Full-Bleed Swipe + Right-Middle Floating Thumb Bar + 2-Tier Delete)

private struct PhotoScreeningDeckView: View {
    @Bindable var viewModel: DarkroomViewModel
    let items: [MediaBinItem]
    let isLandscape: Bool
    let onOpenSmartFilter: () -> Void

    @State private var currentItemID: UUID?
    @State private var isGridMode: Bool = false
    @State private var onlyRatedFilter: Bool = false
    @State private var deletingTarget: MediaBinItem?
    @State private var selectedBatchIDs: Set<UUID> = []
    @State private var isGridMultiSelectActive: Bool = false
    @State private var isShowingBatchDeleteDialog: Bool = false
    @State private var isShowingBatchDownloadDialog: Bool = false
    @State private var isShowingBatchAIRetouchSheet: Bool = false

    private var displayedItems: [MediaBinItem] {
        onlyRatedFilter ? items.filter { $0.rating > 0 } : items
    }

    private var currentItem: MediaBinItem? {
        if let id = currentItemID, let found = displayedItems.first(where: { $0.id == id }) {
            return found
        }
        return displayedItems.first
    }

    private var currentIndex: Int {
        guard let currentItem, let idx = displayedItems.firstIndex(where: { $0.id == currentItem.id }) else { return 0 }
        return idx
    }

    private var isFullBleedLandscapePhoto: Bool {
        isLandscape && !isGridMode && !displayedItems.isEmpty
    }

    var body: some View {
        VStack(spacing: isFullBleedLandscapePhoto ? 0 : 8) {
            if !isFullBleedLandscapePhoto {
                // Compact Screening top strip (portrait or grid overview)
                HStack(spacing: 8) {
                    if isLandscape {
                        Button {
                            viewModel.switchTab(to: .mediaBin)
                        } label: {
                            Label("素材库", systemImage: "chevron.left")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(VeyoTheme.surface, in: Capsule())
                                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isGridMode.toggle()
                        }
                    } label: {
                        Label(isGridMode ? "单张滑切" : "网格总览", systemImage: isGridMode ? "rectangle.portrait" : "square.grid.3x3")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.surface, in: Capsule())
                            .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            onlyRatedFilter.toggle()
                        }
                    } label: {
                        Label(onlyRatedFilter ? "仅看已选" : "全部照片", systemImage: onlyRatedFilter ? "star.fill" : "photo.stack")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(onlyRatedFilter ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(onlyRatedFilter ? VeyoTheme.accent : VeyoTheme.surface, in: Capsule())
                            .overlay(Capsule().stroke(onlyRatedFilter ? VeyoTheme.accent : VeyoTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    if isGridMode && !displayedItems.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if isGridMultiSelectActive || !selectedBatchIDs.isEmpty {
                                    isGridMultiSelectActive = false
                                    selectedBatchIDs.removeAll()
                                } else {
                                    isGridMultiSelectActive = true
                                }
                            }
                        } label: {
                            let active = isGridMultiSelectActive || !selectedBatchIDs.isEmpty
                            Label(active ? "取消多选" : "批量选择", systemImage: active ? "checkmark.circle.fill" : "checklist")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? VeyoTheme.accent : VeyoTheme.surface, in: Capsule())
                                .overlay(Capsule().stroke(active ? VeyoTheme.accent : VeyoTheme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if !displayedItems.isEmpty {
                        Text("\(currentIndex + 1) / \(displayedItems.count)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(VeyoTheme.surface, in: Capsule())
                    }
                }
                .padding(.horizontal, 14)
            }

            if displayedItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "star.slash")
                        .font(.title2)
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text(onlyRatedFilter ? "暂无已评分照片" : "暂无照片")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    if onlyRatedFilter {
                        Button("查看全部照片") { onlyRatedFilter = false }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.accent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isGridMode {
                photoGridView
            } else {
                // Full-bleed single-photo horizontal swipe deck + right-middle floating thumb action bar
                ZStack {
                    TabView(selection: Binding(
                        get: { currentItem?.id ?? displayedItems.first?.id ?? UUID() },
                        set: { currentItemID = $0 }
                    )) {
                        ForEach(displayedItems) { item in
                            ScreeningPhotoSlideView(
                                viewModel: viewModel,
                                item: item,
                                isLandscape: isLandscape
                            )
                            .tag(item.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .background(VeyoTheme.canvas)

                    // Subtle accent outline when current photo is in batch selection
                    if let active = currentItem, selectedBatchIDs.contains(active.id) {
                        RoundedRectangle(cornerRadius: isFullBleedLandscapePhoto ? 0 : 16, style: .continuous)
                            .stroke(VeyoTheme.accent.opacity(0.85), lineWidth: 2.5)
                            .allowsHitTesting(false)
                    }

                    // Landscape floating top-left HUD (keeps wide photos edge-to-edge while preserving navigation)
                    if isFullBleedLandscapePhoto {
                        VStack {
                            HStack(spacing: 8) {
                                Button {
                                    viewModel.switchTab(to: .mediaBin)
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .frame(width: 28, height: 28)
                                        .background(.ultraThinMaterial, in: Circle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        isGridMode = true
                                    }
                                } label: {
                                    Label("网格", systemImage: "square.grid.3x3")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .background(.ultraThinMaterial, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        onlyRatedFilter.toggle()
                                    }
                                } label: {
                                    Label(onlyRatedFilter ? "仅已选" : "全部", systemImage: onlyRatedFilter ? "star.fill" : "photo.stack")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(onlyRatedFilter ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .background(onlyRatedFilter ? AnyShapeStyle(VeyoTheme.accent) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Text("\(currentIndex + 1) / \(displayedItems.count)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())

                                Spacer()
                            }
                            .padding(.leading, 14)
                            .padding(.top, 10)
                            Spacer()
                        }
                    }

                    // Right-middle floating vertical action buttons (ergonomic one-handed thumb zone)
                    if let active = currentItem {
                        HStack {
                            Spacer()
                            rightFloatingThumbBar(for: active, isCompactLandscape: isLandscape)
                                .padding(.trailing, isLandscape ? 14 : 12)
                        }
                    }

                    // Bottom bar: Batch Action Bar when items are selected, otherwise filename + star pill
                    if !selectedBatchIDs.isEmpty {
                        VStack {
                            Spacer()
                            batchActionBar
                                .padding(.bottom, isLandscape ? 10 : 12)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let active = currentItem {
                        VStack {
                            Spacer()
                            HStack(spacing: 8) {
                                Text(active.filename)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let badge = active.photoFormatBadge {
                                    Text(badge)
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(VeyoTheme.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(VeyoTheme.accent.opacity(0.16), in: Capsule())
                                }
                                if active.rating > 0 {
                                    HStack(spacing: 2) {
                                        ForEach(0..<active.rating, id: \.self) { _ in
                                            Image(systemName: "star.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(VeyoTheme.ratingStar)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                            .padding(.bottom, isLandscape ? 10 : 12)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: isFullBleedLandscapePhoto ? 0 : 16, style: .continuous))
                .padding(.horizontal, isFullBleedLandscapePhoto ? 0 : 8)
                .padding(.bottom, isFullBleedLandscapePhoto ? 0 : 6)
            }
        }
        .onAppear {
            if currentItemID == nil {
                currentItemID = displayedItems.first?.id
            }
        }
        .onChange(of: items.map(\.id)) { _, newIDs in
            let valid = Set(newIDs)
            selectedBatchIDs = selectedBatchIDs.intersection(valid)
            if selectedBatchIDs.isEmpty {
                isGridMultiSelectActive = false
            }
        }
        .confirmationDialog(
            "删除照片「\(deletingTarget?.filename ?? "")」",
            isPresented: Binding(
                get: { deletingTarget != nil },
                set: { if !$0 { deletingTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("仅移出项目（保留源文件）") {
                guard let target = deletingTarget else { return }
                deletingTarget = nil
                selectedBatchIDs.remove(target.id)
                advanceSelectionBeforeRemoving([target.id])
                Task {
                    await viewModel.removeItemsFromProject(ids: [target.id], deleteOriginalFiles: false)
                }
            }
            Button("连同源文件一并删除", role: .destructive) {
                guard let target = deletingTarget else { return }
                deletingTarget = nil
                selectedBatchIDs.remove(target.id)
                advanceSelectionBeforeRemoving([target.id])
                Task {
                    await viewModel.removeItemsFromProject(ids: [target.id], deleteOriginalFiles: true)
                }
            }
            Button("取消", role: .cancel) {
                deletingTarget = nil
            }
        } message: {
            Text("选择「仅移出项目」不会改动你的相册或外接硬盘原图；选择「连同源文件删除」将彻底释放存储空间。")
        }
        .confirmationDialog(
            "批量删除已选的 \(selectedBatchIDs.count) 张照片",
            isPresented: $isShowingBatchDeleteDialog,
            titleVisibility: .visible
        ) {
            Button("仅移出项目（保留源文件）") {
                let ids = selectedBatchIDs
                selectedBatchIDs.removeAll()
                isGridMultiSelectActive = false
                advanceSelectionBeforeRemoving(ids)
                Task {
                    await viewModel.removeItemsFromProject(ids: ids, deleteOriginalFiles: false)
                }
            }
            Button("连同源文件一并删除", role: .destructive) {
                let ids = selectedBatchIDs
                selectedBatchIDs.removeAll()
                isGridMultiSelectActive = false
                advanceSelectionBeforeRemoving(ids)
                Task {
                    await viewModel.removeItemsFromProject(ids: ids, deleteOriginalFiles: true)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将对已选择的 \(selectedBatchIDs.count) 张照片执行批量移除或彻底删除原文件。")
        }
        .confirmationDialog(
            "将已选的 \(selectedBatchIDs.count) 张照片存到系统「照片」",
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
        .overlay {
            if viewModel.isBatchDownloadingToPhotos {
                screeningBatchDownloadOverlay
            }
        }
        .sheet(isPresented: $isShowingBatchAIRetouchSheet) {
            BatchAIRetouchSheetView(
                viewModel: viewModel,
                targetItemIDs: selectedBatchIDs,
                onGoToBatchExport: {
                    isShowingBatchAIRetouchSheet = false
                    selectedBatchIDs.removeAll()
                    isGridMultiSelectActive = false
                    viewModel.dismissBatchAIRetouchSummary()
                    viewModel.switchTab(to: .export)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var photoGridView: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 6)], spacing: 6) {
                    ForEach(displayedItems) { item in
                        photoGridCell(for: item)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, selectedBatchIDs.isEmpty ? 16 : 76)
            }

            if !selectedBatchIDs.isEmpty {
                batchActionBar
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func photoGridCell(for item: MediaBinItem) -> some View {
        let isBatchSelected = selectedBatchIDs.contains(item.id)
        let isCurrent = currentItem?.id == item.id
        let strokeColor: Color = isBatchSelected ? VeyoTheme.accent : (isCurrent ? VeyoTheme.accent.opacity(0.7) : VeyoTheme.border)
        let strokeWidth: CGFloat = isBatchSelected ? 2.5 : (isCurrent ? 2 : 0.75)

        return Button {
            if isGridMultiSelectActive || !selectedBatchIDs.isEmpty {
                toggleBatchSelection(for: item.id)
            } else {
                currentItemID = item.id
                withAnimation(.easeInOut(duration: 0.18)) {
                    isGridMode = false
                }
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let thumb = viewModel.thumbnails[item.id] {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 112)
                        .clipped()
                } else {
                    VeyoTheme.surface
                        .frame(height: 112)
                        .overlay(Image(systemName: "photo").foregroundStyle(VeyoTheme.textMuted))
                }

                if isGridMultiSelectActive || !selectedBatchIDs.isEmpty {
                    VStack {
                        HStack {
                            Image(systemName: isBatchSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isBatchSelected ? VeyoTheme.accent : Color.white.opacity(0.85))
                                .shadow(color: .black.opacity(0.6), radius: 3)
                                .padding(6)
                            Spacer()
                        }
                        Spacer()
                    }
                }

                photoGridBadges(for: item)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(strokeColor, lineWidth: strokeWidth)
            )
        }
        .buttonStyle(.plain)
    }

    private func photoGridBadges(for item: MediaBinItem) -> some View {
        HStack(spacing: 4) {
            if viewModel.isPhotoAIRetouched(id: item.id) {
                HStack(spacing: 2) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 8, weight: .semibold))
                    Text("AI已修")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(VeyoTheme.accent.opacity(0.92), in: Capsule())
            }
            if item.rating > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8))
                    Text("\(item.rating)")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                }
                .foregroundStyle(VeyoTheme.ratingStar)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.68), in: Capsule())
            }
        }
        .padding(5)
    }

    private func toggleBatchSelection(for id: UUID) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeInOut(duration: 0.16)) {
            if selectedBatchIDs.contains(id) {
                selectedBatchIDs.remove(id)
            } else {
                selectedBatchIDs.insert(id)
            }
        }
    }

    private var batchActionBar: some View {
        let count = selectedBatchIDs.count
        let allSelected = !displayedItems.isEmpty && displayedItems.allSatisfy { selectedBatchIDs.contains($0.id) }
        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if allSelected {
                                selectedBatchIDs.removeAll()
                            } else {
                                selectedBatchIDs = Set(displayedItems.map(\.id))
                            }
                        }
                    } label: {
                        Text(allSelected ? "取消全选" : "已选 \(count)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(VeyoTheme.accent.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    // Batch Rating Menu (1–5★ / Clear)
                    Menu {
                        ForEach([5, 4, 3, 2, 1, 0], id: \.self) { stars in
                            Button {
                                let ids = selectedBatchIDs
                                viewModel.setRating(stars, for: ids)
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedBatchIDs.removeAll()
                                    isGridMultiSelectActive = false
                                }
                            } label: {
                                Label(
                                    stars == 0 ? "清除评分" : "批量评为 \(stars) 星",
                                    systemImage: stars == 0 ? "star.slash" : "star.fill"
                                )
                            }
                        }
                    } label: {
                        Label("评分", systemImage: "star.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.ratingStar)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    // Batch Keep (marks 5★)
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        let ids = selectedBatchIDs
                        viewModel.setRating(5, for: ids)
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedBatchIDs.removeAll()
                            isGridMultiSelectActive = false
                        }
                    } label: {
                        Label("保留", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    // Batch Download to Apple Photos (Keep or Delete Originals)
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isShowingBatchDownloadDialog = true
                    } label: {
                        Label("存照片", systemImage: "square.and.arrow.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.blue.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isBatchDownloadingToPhotos)

                    // P8 Batch Personal Style AI Retouch
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isShowingBatchAIRetouchSheet = true
                    } label: {
                        Label("AI修图", systemImage: "sparkles")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.purple.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isBatchAIRetouching)

                    // Batch Delete (2-tier confirmation)
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isShowingBatchDeleteDialog = true
                    } label: {
                        Label("删除", systemImage: "trash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    selectedBatchIDs.removeAll()
                    isGridMultiSelectActive = false
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.85))
        .shadow(color: Color.black.opacity(0.38), radius: 12, y: 4)
        .padding(.horizontal, 10)
    }

    private func performBatchDownloadToPhotos(deleteOriginals: Bool) {
        let ids = selectedBatchIDs
        guard !ids.isEmpty else { return }
        if deleteOriginals {
            advanceSelectionBeforeRemoving(ids)
        }
        viewModel.batchDownloadPhotosToLibrary(
            ids: ids,
            deleteOriginalsAfterDownload: deleteOriginals
        ) {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedBatchIDs.removeAll()
                isGridMultiSelectActive = false
            }
        }
    }

    private var screeningBatchDownloadOverlay: some View {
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

    private func rightFloatingThumbBar(for item: MediaBinItem, isCompactLandscape: Bool) -> some View {
        let isPicked = item.rating >= 4
        let isBatchSelected = selectedBatchIDs.contains(item.id)
        return VStack(spacing: isCompactLandscape ? 6 : 10) {
            // 0. Batch Select Toggle (add/remove current photo for batch rating / keep / delete)
            Button {
                toggleBatchSelection(for: item.id)
            } label: {
                ZStack(alignment: .topTrailing) {
                    floatingButtonVisual(
                        icon: isBatchSelected ? "checkmark.square.fill" : "square",
                        label: isBatchSelected ? "已选" : "选择",
                        tint: isBatchSelected ? VeyoTheme.accent : VeyoTheme.textPrimary,
                        compact: isCompactLandscape
                    )
                    if !selectedBatchIDs.isEmpty {
                        Text("\(selectedBatchIDs.count)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(VeyoTheme.accent, in: Capsule())
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(.plain)

            // 1. Quick Pick / Keep (toggles 5★)
            floatingActionButton(
                icon: isPicked ? "checkmark.circle.fill" : "checkmark.circle",
                label: isPicked ? "已保留" : "保留",
                tint: isPicked ? VeyoTheme.accent : VeyoTheme.textPrimary,
                compact: isCompactLandscape
            ) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                viewModel.setRating(isPicked ? 0 : 5, for: item.id)
            }

            // 2. Quick Star Menu (1–5★)
            Menu {
                ForEach([5, 4, 3, 2, 1, 0], id: \.self) { stars in
                    Button {
                        viewModel.setRating(stars, for: item.id)
                    } label: {
                        Label(stars == 0 ? "清除评分" : "\(stars) 星", systemImage: stars == 0 ? "star.slash" : "star.fill")
                    }
                }
            } label: {
                floatingButtonVisual(
                    icon: item.rating > 0 ? "star.fill" : "star",
                    label: item.rating > 0 ? "\(item.rating)★" : "星级",
                    tint: item.rating > 0 ? VeyoTheme.ratingStar : VeyoTheme.textPrimary,
                    compact: isCompactLandscape
                )
            }
            .buttonStyle(.plain)

            // 3. AI Smart Culling Shortcut
            floatingActionButton(
                icon: "sparkles",
                label: "AI筛选",
                tint: VeyoTheme.accent,
                compact: isCompactLandscape
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpenSmartFilter()
            }

            // 4. Jump straight to Develop
            floatingActionButton(
                icon: "slider.horizontal.3",
                label: "调色",
                tint: VeyoTheme.textPrimary,
                compact: isCompactLandscape
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                    await viewModel.selectAndDevelop(item: item)
                }
            }

            // 5. 2-tier Delete (Remove from Project / Delete Original)
            floatingActionButton(
                icon: "trash",
                label: "删除",
                tint: .red,
                compact: isCompactLandscape
            ) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                deletingTarget = item
            }
        }
        .padding(.vertical, isCompactLandscape ? 8 : 11)
        .padding(.horizontal, isCompactLandscape ? 6 : 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.35), radius: 12, y: 4)
    }

    private func floatingActionButton(
        icon: String,
        label: String,
        tint: Color,
        compact: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            floatingButtonVisual(icon: icon, label: label, tint: tint, compact: compact)
        }
        .buttonStyle(.plain)
    }

    private func floatingButtonVisual(icon: String, label: String, tint: Color, compact: Bool = false) -> some View {
        VStack(spacing: compact ? 1.5 : 3) {
            Image(systemName: icon)
                .font(.system(size: compact ? 15 : 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: compact ? 30 : 36, height: compact ? 22 : 28)
            Text(label)
                .font(.system(size: compact ? 8.5 : 9, weight: .semibold))
                .foregroundStyle(VeyoTheme.textPrimary.opacity(0.92))
        }
        .frame(width: compact ? 38 : 44)
        .contentShape(Rectangle())
    }

    private func advanceSelectionBeforeRemoving(_ removingIDs: Set<UUID>) {
        let remaining = displayedItems.filter { !removingIDs.contains($0.id) }
        guard !remaining.isEmpty else {
            currentItemID = nil
            return
        }
        if let currentID = currentItemID, !removingIDs.contains(currentID) {
            return
        }
        let targetIdx = min(currentIndex, remaining.count - 1)
        currentItemID = remaining[max(0, targetIdx)].id
    }
}

private struct ScreeningPhotoSlideView: View {
    @Bindable var viewModel: DarkroomViewModel
    let item: MediaBinItem
    let isLandscape: Bool

    @State private var loadedImage: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                VeyoTheme.canvas
                if let image = loadedImage ?? viewModel.thumbnails[item.id] {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    ProgressView().tint(VeyoTheme.accent)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task(id: "\(item.id.uuidString)-\(isLandscape)") {
            let maxDim: CGFloat = isLandscape ? 2400 : 1800
            loadedImage = await viewModel.loadScreeningPhotoImage(for: item, maxDimension: maxDim)
        }
    }
}

// MARK: - 2. Video Screening Deck (Zoomable Filmstrip Highlight Timeline + Editable Handles + ±15s Lossless Slimming)

private struct VideoScreeningDeckView: View {
    @Bindable var viewModel: DarkroomViewModel
    let items: [MediaBinItem]

    @State private var currentIndex: Int = 0
    @State private var player: AVPlayer?
    @State private var isPlaying: Bool = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 1
    @State private var pendingInSeconds: Double?
    @State private var selectedHighlightID: UUID?
    @State private var timeObserverToken: Any?
    @State private var isShowingCleanupDialog: Bool = false

    // Zoomable filmstrip timeline state (matches Video Develop / Workspace timeline)
    @State private var pixelsPerSecond: CGFloat = 24
    @State private var pinchBasePPS: CGFloat = 24
    @State private var viewportWidth: CGFloat = 320
    @State private var scrollPosition = ScrollPosition(x: 0)
    @State private var isUserScrollingTimeline: Bool = false
    @State private var isProgrammaticScroll: Bool = false
    @State private var filmstripImages: [UIImage] = []
    @State private var filmstripTask: Task<Void, Never>?

    // Highlight edge-trim drag anchors
    @State private var isTrimmingHighlight: Bool = false
    @State private var trimAnchorStart: Double?
    @State private var trimAnchorEnd: Double?

    private let rulerHeight: CGFloat = 16
    private let trackHeight: CGFloat = 48
    private let maxPPS: CGFloat = 180

    private var minPPS: CGFloat {
        let fit = (max(160, viewportWidth) * 0.85) / max(1, CGFloat(duration))
        return min(8.0, max(0.25, fit))
    }

    private var fitPPS: CGFloat {
        let fit = (max(160, viewportWidth) * 0.85) / max(1, CGFloat(duration))
        return min(maxPPS, max(minPPS, fit))
    }

    private var zoomMultiplier: Double {
        Double(pixelsPerSecond / max(0.1, fitPPS))
    }

    private var currentItem: MediaBinItem? {
        guard !items.isEmpty else { return nil }
        let safeIdx = min(max(0, currentIndex), items.count - 1)
        return items[safeIdx]
    }

    private var currentHighlights: [VideoHighlightSegment] {
        guard let item = currentItem else { return [] }
        return viewModel.videoHighlights(for: item.id)
    }

    private var selectedHighlightEntry: (index: Int, segment: VideoHighlightSegment)? {
        guard let selectedHighlightID else { return nil }
        for (idx, seg) in currentHighlights.enumerated() where seg.id == selectedHighlightID {
            return (idx, seg)
        }
        return nil
    }

    private var plannedMergedRanges: [VideoHighlightMergedRange] {
        VideoHighlightPlanner.planSlimmedSegments(
            highlights: currentHighlights,
            assetDuration: duration,
            handleSeconds: VideoHighlightPlanner.defaultHandleSeconds
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            if let item = currentItem {
                // Top clip stepper bar
                HStack(spacing: 8) {
                    Button {
                        switchVideo(offset: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.surface, in: Circle())
                    }
                    .disabled(currentIndex <= 0)
                    .opacity(currentIndex <= 0 ? 0.35 : 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.filename)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(min(currentIndex + 1, items.count)) / \(items.count) · 总长 \(formatTime(duration))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }

                    Spacer()

                    Button {
                        switchVideo(offset: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.surface, in: Circle())
                    }
                    .disabled(currentIndex >= items.count - 1)
                    .opacity(currentIndex >= items.count - 1 ? 0.35 : 1)
                }
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 14)

                // Video Player Viewport + Right-Middle Floating Action Bar
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black)

                    if let player {
                        VideoPlayer(player: player)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        ProgressView().tint(VeyoTheme.accent)
                    }

                    // Right-middle floating thumb bar
                    HStack {
                        Spacer()
                        videoFloatingThumbBar(for: item)
                            .padding(.trailing, 10)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 10)

                // Zoomable Filmstrip Highlight Timeline & Editing Controls
                highlightMarkingDock(for: item)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
        .task(id: currentItem?.id) {
            await loadCurrentVideoPlayer()
        }
        .onDisappear {
            teardownPlayer()
        }
        .onChange(of: currentTime) { _, newTime in
            if !isUserScrollingTimeline && !isTrimmingHighlight {
                syncScrollToTime(newTime)
            }
        }
        .confirmationDialog(
            "视频清理与高光瘦身",
            isPresented: $isShowingCleanupDialog,
            titleVisibility: .visible
        ) {
            if let item = currentItem {
                Button("1. 仅移出项目（保留完整原视频）") {
                    teardownPlayer()
                    Task {
                        await viewModel.removeItemsFromProject(ids: [item.id], deleteOriginalFiles: false)
                    }
                }

                if !currentHighlights.isEmpty {
                    let savingsPct = Int((VideoHighlightPlanner.estimatedSpaceSavingsRatio(mergedRanges: plannedMergedRanges, assetDuration: duration) * 100).rounded())
                    Button("2. 仅保留 \(currentHighlights.count) 段高光（原片前后留 15s 缓冲，约省 \(savingsPct)%）") {
                        teardownPlayer()
                        Task {
                            await viewModel.extractHighlightsAndSlimOriginalVideo(
                                clipID: item.id,
                                handleSeconds: VideoHighlightPlanner.defaultHandleSeconds
                            )
                        }
                    }
                }

                Button("3. 删除整个源文件（彻底释放空间）", role: .destructive) {
                    teardownPlayer()
                    Task {
                        await viewModel.removeItemsFromProject(ids: [item.id], deleteOriginalFiles: true)
                    }
                }

                Button("取消", role: .cancel) {}
            }
        } message: {
            if currentHighlights.isEmpty {
                Text("尚未标记高光片段。标记高光后可选择「仅保留高光片段」无损删去其余废片，并自动在每段高光前后各保留 15 秒缓冲以便后期扩展。")
            } else {
                Text("已标记 \(currentHighlights.count) 段高光。选择「仅保留高光」将无损直通拆切并自动在每段前后保留 15 秒缓冲，校验无误后再删除原大视频。")
            }
        }
    }

    private func videoFloatingThumbBar(for item: MediaBinItem) -> some View {
        VStack(spacing: 11) {
            Button {
                togglePlayPause()
            } label: {
                thumbVisual(icon: isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "暂停" : "播放", tint: VeyoTheme.textPrimary)
            }
            .buttonStyle(.plain)

            Button {
                pendingInSeconds = currentTime
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                thumbVisual(
                    icon: "bracket.square.left",
                    label: pendingInSeconds != nil ? "重设入点" : "高光入点",
                    tint: pendingInSeconds != nil ? VeyoTheme.accent : VeyoTheme.textPrimary
                )
            }
            .buttonStyle(.plain)

            Button {
                commitHighlightOut(for: item)
            } label: {
                thumbVisual(icon: "sparkles.rectangle.stack", label: "记高光", tint: VeyoTheme.accent)
            }
            .buttonStyle(.plain)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                teardownPlayer()
                Task {
                    await viewModel.selectAndDevelop(item: item)
                }
            } label: {
                thumbVisual(icon: "slider.horizontal.3", label: "调色", tint: VeyoTheme.textPrimary)
            }
            .buttonStyle(.plain)

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player?.pause()
                isPlaying = false
                isShowingCleanupDialog = true
            } label: {
                thumbVisual(icon: "scissors.badge.ellipsis", label: "瘦身/删", tint: .orange)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.8))
    }

    private func thumbVisual(icon: String, label: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 26)
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(VeyoTheme.textPrimary.opacity(0.92))
        }
        .frame(width: 44)
    }

    // MARK: - Zoomable Filmstrip Highlight Timeline Dock

    private func highlightMarkingDock(for item: MediaBinItem) -> some View {
        let savingsPct = Int((VideoHighlightPlanner.estimatedSpaceSavingsRatio(mergedRanges: plannedMergedRanges, assetDuration: duration) * 100).rounded())

        return VStack(alignment: .leading, spacing: 8) {
            // Top Timecode + Step + Zoom + Quick ±5s Row
            HStack(spacing: 6) {
                Text("\(formatTimePrecise(currentTime)) / \(formatTime(duration))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)

                Button("-5s") { seekAndScroll(to: max(0, currentTime - 5)) }
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())

                Button("+5s") { seekAndScroll(to: min(duration, currentTime + 5)) }
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())

                Spacer(minLength: 2)

                // Timeline Zoom Controls (- / x.x× / + / 适配)
                HStack(spacing: 3) {
                    Button {
                        applyZoom(pixelsPerSecond / 1.5)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        applyZoom(fitPPS)
                    } label: {
                        Text(String(format: "%.1f×", max(0.1, zoomMultiplier)))
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        applyZoom(pixelsPerSecond * 1.5)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    let s = max(0, currentTime - 5)
                    let e = min(duration, currentTime + 5)
                    if let newID = viewModel.addVideoHighlight(clipID: item.id, start: s, end: e) {
                        selectedHighlightID = newID
                    }
                } label: {
                    Label("±5s", systemImage: "bolt.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(VeyoTheme.textPrimary)

            // Video Develop-Style Zoomable Filmstrip Timeline with Draggable Highlight Handles
            zoomableHighlightTimeline(for: item)
                .frame(height: rulerHeight + trackHeight + 8)

            // Selected Highlight Precision Edit Bar (Expand / Shorten / Jump / Play)
            if let selected = selectedHighlightEntry {
                selectedHighlightPrecisionBar(for: item, index: selected.index, segment: selected.segment)
            }

            // Pending In Indicator
            if let inSec = pendingInSeconds {
                HStack(spacing: 6) {
                    Circle().fill(Color.yellow).frame(width: 6, height: 6)
                    Text("已设入点 \(formatTimePrecise(inSec)) · 滑到结束位置点右侧「记高光」完成标记")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.yellow)
                    Spacer()
                    Button("清除") { pendingInSeconds = nil }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            // Marked Highlight Chips + Lossless Slimming Trigger
            if !currentHighlights.isEmpty {
                HStack {
                    Text("已标 \(currentHighlights.count) 段高光 · 留 ±15s 缓冲约省 \(savingsPct)% 空间")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Spacer()
                    Button("瘦身/删除") {
                        player?.pause()
                        isPlaying = false
                        isShowingCleanupDialog = true
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.orange, in: Capsule())
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(currentHighlights.enumerated()), id: \.element.id) { idx, seg in
                            let isSelected = (seg.id == selectedHighlightID)
                            HStack(spacing: 5) {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedHighlightID = seg.id
                                    seekAndScroll(to: seg.startSeconds)
                                } label: {
                                    Text("高光\(idx + 1) \(formatTime(seg.startSeconds))–\(formatTime(seg.endSeconds))")
                                        .font(.caption2.monospacedDigit().weight(isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if selectedHighlightID == seg.id {
                                        selectedHighlightID = nil
                                    }
                                    viewModel.removeVideoHighlight(clipID: item.id, highlightID: seg.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(isSelected ? VeyoTheme.onAccent.opacity(0.85) : VeyoTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(isSelected ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                            .overlay(Capsule().stroke(VeyoTheme.accent.opacity(isSelected ? 1 : 0.45), lineWidth: 1))
                        }
                    }
                }
            } else {
                Text("双指捏合可放大时间轴；点击任意高光块可拖拽左右手柄自由扩张或缩短时间。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textMuted)
            }
        }
        .padding(10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private func zoomableHighlightTimeline(for item: MediaBinItem) -> some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let halfWidth = width / 2
            let trackWidth = max(48, CGFloat(duration) * pixelsPerSecond)

            ZStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        // Adaptive Time Ruler
                        highlightTimeRuler(trackWidth: trackWidth)
                            .frame(width: trackWidth, height: rulerHeight)

                        // Filmstrip + ±15s Safety Buffers + Editable Highlight Overlays
                        ZStack(alignment: .leading) {
                            // 1. Video Frame Filmstrip Background
                            filmstripTrack(trackWidth: trackWidth)
                                .frame(width: trackWidth, height: trackHeight)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(VeyoTheme.border, lineWidth: 1)
                                )
                                .onTapGesture {
                                    selectedHighlightID = nil
                                }

                            // 2. ±15s Safety-Buffer Windows (translucent)
                            ForEach(plannedMergedRanges) { merged in
                                let x = CGFloat(merged.paddedStart) * pixelsPerSecond
                                let w = max(6, CGFloat(merged.paddedDurationSeconds) * pixelsPerSecond)
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(VeyoTheme.accent.opacity(0.18))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                VeyoTheme.accent.opacity(0.55),
                                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                            )
                                    )
                                    .frame(width: w, height: trackHeight)
                                    .offset(x: x)
                                    .allowsHitTesting(false)
                            }

                            // 3. Interactive Highlight Segments + Draggable In/Out Handles
                            ForEach(Array(currentHighlights.enumerated()), id: \.element.id) { idx, seg in
                                highlightOverlayBlock(for: item, index: idx, segment: seg)
                            }

                            // 4. Pending In Marker
                            if let inSec = pendingInSeconds {
                                let x = CGFloat(inSec) * pixelsPerSecond
                                Rectangle()
                                    .fill(Color.yellow)
                                    .frame(width: 2.5, height: trackHeight + 4)
                                    .offset(x: x)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(width: trackWidth, height: trackHeight)
                        .coordinateSpace(name: "highlightTimeline")
                    }
                    .padding(.horizontal, halfWidth)
                }
                .scrollPosition($scrollPosition)
                .onScrollPhaseChange { _, newPhase in
                    switch newPhase {
                    case .interacting, .decelerating:
                        if !isUserScrollingTimeline {
                            isUserScrollingTimeline = true
                            if isPlaying {
                                player?.pause()
                                isPlaying = false
                            }
                        }
                    case .idle:
                        if isUserScrollingTimeline {
                            isUserScrollingTimeline = false
                            seek(to: currentTime, accurate: true)
                        }
                    default:
                        break
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { scrollGeo in
                    scrollGeo.contentOffset.x + scrollGeo.contentInsets.leading
                } action: { _, newOffset in
                    guard !isProgrammaticScroll,
                          isUserScrollingTimeline,
                          !isTrimmingHighlight,
                          pixelsPerSecond > 0 else { return }
                    let target = min(max(0, Double(newOffset / pixelsPerSecond)), duration)
                    if abs(target - currentTime) > 0.004 {
                        currentTime = target
                        seek(to: target, accurate: false)
                    }
                }
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            let clamped = min(maxPPS, max(minPPS, pinchBasePPS * scale))
                            pixelsPerSecond = clamped
                            syncScrollToTime(currentTime)
                        }
                        .onEnded { _ in
                            pinchBasePPS = pixelsPerSecond
                        }
                )

                // Fixed-Center White Playhead
                VStack(spacing: 0) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: trackHeight + 8)
                }
                .shadow(color: .black.opacity(0.65), radius: 3)
                .allowsHitTesting(false)
            }
            .onAppear {
                viewportWidth = width
            }
            .onChange(of: width) { _, newW in
                viewportWidth = newW
            }
        }
    }

    private func highlightTimeRuler(trackWidth: CGFloat) -> some View {
        let candidates: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = candidates.first(where: { CGFloat($0) * pixelsPerSecond >= 52 }) ?? 600
        let count = Int(floor(duration / step))
        let tickValues: [Double] = (0...max(0, count)).map { Double($0) * step }

        return ZStack(alignment: .leading) {
            ForEach(tickValues, id: \.self) { sec in
                let x = CGFloat(sec) * pixelsPerSecond
                VStack(alignment: .leading, spacing: 1) {
                    Text(step < 1 ? formatTimePrecise(sec) : formatTime(sec))
                        .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(VeyoTheme.textMuted)
                        .fixedSize()
                    Rectangle()
                        .fill(VeyoTheme.border)
                        .frame(width: 1, height: 4)
                }
                .offset(x: x)
            }
        }
        .frame(width: trackWidth, height: rulerHeight, alignment: .leading)
        .allowsHitTesting(false)
    }

    private func filmstripTrack(trackWidth: CGFloat) -> some View {
        Group {
            if filmstripImages.isEmpty {
                Rectangle()
                    .fill(VeyoTheme.controlSurface)
            } else {
                let tileWidth = max(1, trackWidth / CGFloat(filmstripImages.count))
                HStack(spacing: 0) {
                    ForEach(Array(filmstripImages.enumerated()), id: \.offset) { _, img in
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: tileWidth, height: trackHeight)
                            .clipped()
                    }
                }
            }
        }
    }

    private func highlightOverlayBlock(
        for item: MediaBinItem,
        index: Int,
        segment: VideoHighlightSegment
    ) -> some View {
        let isSelected = (segment.id == selectedHighlightID)
        let x = CGFloat(segment.startSeconds) * pixelsPerSecond
        let w = max(24, CGFloat(segment.durationSeconds) * pixelsPerSecond)
        let handleWidth: CGFloat = 13

        return ZStack(alignment: .leading) {
            // Highlight fill + border
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(VeyoTheme.accent.opacity(isSelected ? 0.36 : 0.28))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.accent.opacity(0.75), lineWidth: isSelected ? 2.5 : 1.5)
                )
                .overlay {
                    if w >= 38 {
                        Text(isSelected ? "#\(index + 1) · \(String(format: "%.1fs", segment.durationSeconds))" : "#\(index + 1)")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.62), in: Capsule())
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: w, height: trackHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    selectedHighlightID = segment.id
                }

            // Draggable Left (In) & Right (Out) Trim Handles when selected
            if isSelected {
                // Left Handle (Expand / Shorten Start)
                highlightTrimHandle(width: handleWidth, height: trackHeight)
                    .offset(x: -handleWidth * 0.35)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("highlightTimeline"))
                            .onChanged { value in
                                if trimAnchorStart == nil {
                                    trimAnchorStart = segment.startSeconds
                                    trimAnchorEnd = segment.endSeconds
                                    isTrimmingHighlight = true
                                    if isPlaying {
                                        player?.pause()
                                        isPlaying = false
                                    }
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                                let anchorStart = trimAnchorStart ?? segment.startSeconds
                                let anchorEnd = trimAnchorEnd ?? segment.endSeconds
                                let deltaSec = Double(value.translation.width / max(0.1, pixelsPerSecond))
                                let newStart = min(
                                    max(0, anchorStart + deltaSec),
                                    max(0, anchorEnd - VideoHighlightPlanner.minimumHighlightDuration)
                                )
                                viewModel.updateVideoHighlight(
                                    clipID: item.id,
                                    highlightID: segment.id,
                                    start: newStart,
                                    end: anchorEnd,
                                    maxDuration: duration
                                )
                                seek(to: newStart, accurate: false)
                            }
                            .onEnded { _ in
                                let finalStart = viewModel.videoHighlights(for: item.id)
                                    .first(where: { $0.id == segment.id })?.startSeconds ?? currentTime
                                trimAnchorStart = nil
                                trimAnchorEnd = nil
                                isTrimmingHighlight = false
                                seek(to: finalStart, accurate: true)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                    )

                // Right Handle (Expand / Shorten End)
                highlightTrimHandle(width: handleWidth, height: trackHeight)
                    .offset(x: w - handleWidth * 0.65)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("highlightTimeline"))
                            .onChanged { value in
                                if trimAnchorEnd == nil {
                                    trimAnchorStart = segment.startSeconds
                                    trimAnchorEnd = segment.endSeconds
                                    isTrimmingHighlight = true
                                    if isPlaying {
                                        player?.pause()
                                        isPlaying = false
                                    }
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                                let anchorStart = trimAnchorStart ?? segment.startSeconds
                                let anchorEnd = trimAnchorEnd ?? segment.endSeconds
                                let deltaSec = Double(value.translation.width / max(0.1, pixelsPerSecond))
                                let newEnd = max(
                                    min(duration, anchorEnd + deltaSec),
                                    min(duration, anchorStart + VideoHighlightPlanner.minimumHighlightDuration)
                                )
                                viewModel.updateVideoHighlight(
                                    clipID: item.id,
                                    highlightID: segment.id,
                                    start: anchorStart,
                                    end: newEnd,
                                    maxDuration: duration
                                )
                                seek(to: newEnd, accurate: false)
                            }
                            .onEnded { _ in
                                let finalEnd = viewModel.videoHighlights(for: item.id)
                                    .first(where: { $0.id == segment.id })?.endSeconds ?? currentTime
                                trimAnchorStart = nil
                                trimAnchorEnd = nil
                                isTrimmingHighlight = false
                                seek(to: finalEnd, accurate: true)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                    )
            }
        }
        .offset(x: x)
        .zIndex(isSelected ? 10 : 5)
    }

    private func highlightTrimHandle(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(VeyoTheme.accent)
                .frame(width: width, height: height)
            Capsule()
                .fill(VeyoTheme.onAccent)
                .frame(width: 2.5, height: max(14, height * 0.44))
        }
        .contentShape(Rectangle().inset(by: -10))
    }

    private func selectedHighlightPrecisionBar(
        for item: MediaBinItem,
        index: Int,
        segment: VideoHighlightSegment
    ) -> some View {
        HStack(spacing: 6) {
            Text("高光#\(index + 1) \(formatTimePrecise(segment.startSeconds))–\(formatTimePrecise(segment.endSeconds))")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(VeyoTheme.accent)
                .lineLimit(1)

            Spacer(minLength: 2)

            Button("入点至此") {
                let target = min(currentTime, segment.endSeconds - VideoHighlightPlanner.minimumHighlightDuration)
                guard target >= 0 else { return }
                viewModel.updateVideoHighlight(
                    clipID: item.id,
                    highlightID: segment.id,
                    start: target,
                    end: segment.endSeconds,
                    maxDuration: duration
                )
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(VeyoTheme.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(VeyoTheme.controlSurface, in: Capsule())
            .disabled(currentTime >= segment.endSeconds - VideoHighlightPlanner.minimumHighlightDuration)
            .opacity(currentTime >= segment.endSeconds - VideoHighlightPlanner.minimumHighlightDuration ? 0.35 : 1)

            Button("出点至此") {
                let target = max(currentTime, segment.startSeconds + VideoHighlightPlanner.minimumHighlightDuration)
                guard target <= duration else { return }
                viewModel.updateVideoHighlight(
                    clipID: item.id,
                    highlightID: segment.id,
                    start: segment.startSeconds,
                    end: target,
                    maxDuration: duration
                )
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(VeyoTheme.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(VeyoTheme.controlSurface, in: Capsule())
            .disabled(currentTime <= segment.startSeconds + VideoHighlightPlanner.minimumHighlightDuration)
            .opacity(currentTime <= segment.startSeconds + VideoHighlightPlanner.minimumHighlightDuration ? 0.35 : 1)

            Button {
                seekAndScroll(to: segment.startSeconds)
                player?.play()
                isPlaying = true
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(width: 24, height: 22)
                    .background(VeyoTheme.accent, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(VeyoTheme.controlSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(VeyoTheme.accent.opacity(0.35), lineWidth: 0.8))
    }

    // MARK: - Highlight Marking & Zoom Helpers

    private func applyZoom(_ nextPPS: CGFloat) {
        let clamped = min(maxPPS, max(minPPS, nextPPS))
        pixelsPerSecond = clamped
        pinchBasePPS = clamped
        syncScrollToTime(currentTime)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func syncScrollToTime(_ seconds: Double) {
        let targetX = max(0, CGFloat(min(max(0, seconds), duration)) * pixelsPerSecond)
        isProgrammaticScroll = true
        scrollPosition.scrollTo(x: targetX)
        DispatchQueue.main.async {
            self.isProgrammaticScroll = false
        }
    }

    private func seekAndScroll(to seconds: Double) {
        seek(to: seconds, accurate: true)
        syncScrollToTime(seconds)
    }

    private func commitHighlightOut(for item: MediaBinItem) {
        if let inSec = pendingInSeconds {
            let start = min(inSec, currentTime)
            let end = max(inSec, currentTime)
            if (end - start) >= VideoHighlightPlanner.minimumHighlightDuration {
                if let newID = viewModel.addVideoHighlight(clipID: item.id, start: start, end: end) {
                    selectedHighlightID = newID
                }
                pendingInSeconds = nil
                return
            }
        }
        // Fallback when Out tapped without prior In: mark [current - 5s, current + 5s]
        let s = max(0, currentTime - 5)
        let e = min(duration, currentTime + 5)
        if let newID = viewModel.addVideoHighlight(clipID: item.id, start: s, end: e) {
            selectedHighlightID = newID
        }
        pendingInSeconds = nil
    }

    private func switchVideo(offset: Int) {
        let next = min(max(0, currentIndex + offset), max(0, items.count - 1))
        guard next != currentIndex else { return }
        teardownPlayer()
        pendingInSeconds = nil
        selectedHighlightID = nil
        currentIndex = next
    }

    private func loadCurrentVideoPlayer() async {
        teardownPlayer()
        guard let item = currentItem else { return }
        guard let url = await viewModel.resolvePlayableVideoURL(for: item) else { return }
        let asset = AVURLAsset(url: url)
        let loadedDuration = (try? await asset.load(.duration).seconds) ?? item.metadata?.durationSeconds ?? 1.0
        let safeDuration = max(0.5, loadedDuration.isFinite ? loadedDuration : 1.0)
        duration = safeDuration
        currentTime = 0
        pendingInSeconds = nil
        selectedHighlightID = currentHighlights.first?.id

        let initialPPS = fitPPS
        pixelsPerSecond = initialPPS
        pinchBasePPS = initialPPS
        syncScrollToTime(0)

        let avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        let token = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            MainActor.assumeIsolated {
                let sec = time.seconds
                if sec.isFinite && !self.isUserScrollingTimeline && !self.isTrimmingHighlight {
                    self.currentTime = sec
                }
            }
        }
        self.timeObserverToken = token
        self.player = avPlayer

        startFilmstripGeneration(url: url, clipID: item.id, totalDuration: safeDuration)
    }

    private func startFilmstripGeneration(url: URL, clipID: UUID, totalDuration: Double) {
        filmstripTask?.cancel()
        filmstripImages = []
        let slotCount = min(24, max(10, Int((totalDuration / 3.0).rounded(.up))))

        filmstripTask = Task(priority: .utility) {
            let chunks: [Range<Int>] = [
                0..<min(4, slotCount),
                min(4, slotCount)..<min(12, slotCount),
                min(12, slotCount)..<slotCount
            ].filter { !$0.isEmpty }

            var accumulated: [UIImage] = []
            accumulated.reserveCapacity(slotCount)

            for range in chunks {
                if Task.isCancelled { return }
                let batch = await Self.extractFilmstripBatch(
                    url: url,
                    totalDuration: totalDuration,
                    slotCount: slotCount,
                    range: range
                )
                if Task.isCancelled { return }
                accumulated.append(contentsOf: batch)
                guard currentItem?.id == clipID else { return }
                filmstripImages = accumulated
            }
        }
    }

    private nonisolated static func extractFilmstripBatch(
        url: URL,
        totalDuration: Double,
        slotCount: Int,
        range: Range<Int>
    ) async -> [UIImage] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 140, height: 96)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)

        var batch: [UIImage] = []
        batch.reserveCapacity(range.count)
        for i in range {
            if Task.isCancelled { break }
            let sampleSec = totalDuration * (Double(i) + 0.5) / Double(slotCount)
            let cmTime = CMTime(seconds: min(max(0, sampleSec), max(0, totalDuration - 0.02)), preferredTimescale: 600)
            if let result = try? await generator.image(at: cmTime) {
                batch.append(UIImage(cgImage: result.image))
            }
        }
        return batch
    }

    private func teardownPlayer() {
        filmstripTask?.cancel()
        filmstripTask = nil
        if let token = timeObserverToken, let p = player {
            p.removeTimeObserver(token)
        }
        timeObserverToken = nil
        player?.pause()
        player = nil
        isPlaying = false
        isUserScrollingTimeline = false
        isTrimmingHighlight = false
        trimAnchorStart = nil
        trimAnchorEnd = nil
    }

    private func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    private func seek(to seconds: Double, accurate: Bool = true) {
        let clamped = min(max(0, seconds), duration)
        currentTime = clamped
        let tol = accurate ? CMTime.zero : CMTime(seconds: 0.06, preferredTimescale: 600)
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func formatTimePrecise(_ seconds: Double) -> String {
        let safe = max(0, seconds.isFinite ? seconds : 0)
        let mins = Int(safe) / 60
        let rem = safe - Double(mins * 60)
        return String(format: "%02d:%04.1f", mins, rem)
    }
}

// MARK: - P8 Batch AI Retouching Sheet (iOS)

private struct BatchAIRetouchSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    let targetItemIDs: Set<UUID>
    let onGoToBatchExport: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selectedModelID: UUID? = nil // nil = 自动匹配最佳个人风格
    @State private var intensity: Double = 1.0
    @State private var preserveGeometry: Bool = true
    @State private var applyBeautyBody: Bool = false

    private var models: [PersonalStyleModel] {
        viewModel.aiGovernance.personalModels
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    if models.isEmpty {
                        emptyModelsCard
                    } else {
                        modelSelectionSection
                        optionsSection
                        progressOrSummarySection
                        actionButtonsSection
                    }
                }
                .padding(16)
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("批量 AI 修图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var headerCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.title3)
                .foregroundStyle(Color.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text("批量个人 AI 修图（\(targetItemIDs.count) 张照片）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("结合端侧个人风格模型对选片结果批量初修，完成后可一键进入批量 RAW 出图。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var emptyModelsCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .font(.title2)
                .foregroundStyle(VeyoTheme.textSecondary)
            Text("暂无已训练的个人风格模型")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("请先在「AI 风格中心」用你的修图记录训练模型，或通过局域网同步从 Mac 拉取风格权重。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
                viewModel.isPersonalStyleSheetPresented = true
            } label: {
                Label("前往 AI 风格中心", systemImage: "sparkles.rectangle.stack")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(VeyoTheme.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var modelSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选择风格模型")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

            modelOptionRow(
                title: "自动匹配最佳个人风格",
                subtitle: "根据每张照片的曝光、时段与场景自动选择最契合的个人模型",
                isSelected: selectedModelID == nil
            ) {
                selectedModelID = nil
            }

            ForEach(models) { model in
                modelOptionRow(
                    title: model.name,
                    subtitle: "v\(model.version) · \(model.sampleCount) 样本 · \(model.origin.displayBadge)",
                    isSelected: selectedModelID == model.id
                ) {
                    selectedModelID = model.id
                }
            }
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("风格强度")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text("\(Int((intensity * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
            }
            Slider(value: $intensity, in: 0.2...1.0, step: 0.05)
                .tint(VeyoTheme.accent)

            Toggle("保留已有裁切与旋转", isOn: $preserveGeometry)
                .font(.caption)
                .tint(VeyoTheme.accent)

            Toggle("同步应用人像美颜 / 美体偏好", isOn: $applyBeautyBody)
                .font(.caption)
                .tint(VeyoTheme.accent)
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var progressOrSummarySection: some View {
        if viewModel.isBatchAIRetouching {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text(viewModel.batchAIRetouchStatusText)
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(viewModel.batchAIRetouchCurrentIndex)/\(viewModel.batchAIRetouchTotalCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.accent)
                }
                ProgressView(value: viewModel.batchAIRetouchOverallProgress)
                    .tint(Color.purple)
            }
            .padding(12)
            .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        } else if let summary = viewModel.batchAIRetouchCompletedSummary {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(summary)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                Button {
                    onGoToBatchExport()
                } label: {
                    Label("去批量导出（RAW 高速出图）", systemImage: "square.and.arrow.up.on.square.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
            .padding(12)
            .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var actionButtonsSection: some View {
        HStack(spacing: 10) {
            if viewModel.isBatchAIRetouching {
                Button("取消", role: .destructive) {
                    viewModel.cancelBatchAIRetouch()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            } else {
                Button {
                    viewModel.runBatchPersonalStyleRetouch(
                        itemIDs: targetItemIDs,
                        modelID: selectedModelID,
                        intensity: intensity,
                        preserveGeometry: preserveGeometry,
                        applyBeautyBody: applyBeautyBody
                    )
                } label: {
                    Label("开始批量 AI 修图", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.purple)
            }
        }
    }

    private func modelOptionRow(title: String, subtitle: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.purple : VeyoTheme.textMuted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding(10)
            .background(isSelected ? Color.purple.opacity(0.14) : VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.purple.opacity(0.6) : VeyoTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
