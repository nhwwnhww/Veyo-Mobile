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
        VStack(spacing: 8) {
            if hasBothMediaTypes {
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
                    onOpenSmartFilter: onOpenSmartFilter
                )
            } else {
                VideoScreeningDeckView(
                    viewModel: viewModel,
                    items: videoItems
                )
            }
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
    let onOpenSmartFilter: () -> Void

    @State private var currentItemID: UUID?
    @State private var isGridMode: Bool = false
    @State private var onlyRatedFilter: Bool = false
    @State private var deletingTarget: MediaBinItem?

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

    var body: some View {
        VStack(spacing: 8) {
            // Compact Screening top strip
            HStack(spacing: 8) {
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
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 6)], spacing: 6) {
                        ForEach(displayedItems) { item in
                            Button {
                                currentItemID = item.id
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isGridMode = false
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
                                        .padding(5)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(currentItem?.id == item.id ? VeyoTheme.accent : VeyoTheme.border, lineWidth: currentItem?.id == item.id ? 2 : 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
                }
            } else {
                // Full-bleed single-photo horizontal swipe deck + right-middle floating thumb action bar
                ZStack {
                    TabView(selection: Binding(
                        get: { currentItem?.id ?? displayedItems.first?.id ?? UUID() },
                        set: { currentItemID = $0 }
                    )) {
                        ForEach(displayedItems) { item in
                            ScreeningPhotoSlideView(viewModel: viewModel, item: item)
                                .tag(item.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .background(VeyoTheme.canvas)

                    // Right-middle floating vertical action buttons (ergonomic one-handed thumb zone)
                    if let active = currentItem {
                        HStack {
                            Spacer()
                            rightFloatingThumbBar(for: active)
                                .padding(.trailing, 12)
                        }
                    }

                    // Bottom filename + star status pill
                    if let active = currentItem {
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
                            .padding(.bottom, 12)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
        }
        .onAppear {
            if currentItemID == nil {
                currentItemID = displayedItems.first?.id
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
                advanceSelectionBeforeRemoving(target.id)
                Task {
                    await viewModel.removeItemsFromProject(ids: [target.id], deleteOriginalFiles: false)
                }
            }
            Button("连同源文件一并删除", role: .destructive) {
                guard let target = deletingTarget else { return }
                deletingTarget = nil
                advanceSelectionBeforeRemoving(target.id)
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
    }

    private func rightFloatingThumbBar(for item: MediaBinItem) -> some View {
        let isPicked = item.rating >= 4
        return VStack(spacing: 12) {
            // 1. Quick Pick / Keep (toggles 5★)
            floatingActionButton(
                icon: isPicked ? "checkmark.circle.fill" : "checkmark.circle",
                label: isPicked ? "已选" : "保留",
                tint: isPicked ? VeyoTheme.accent : VeyoTheme.textPrimary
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
                    tint: item.rating > 0 ? VeyoTheme.ratingStar : VeyoTheme.textPrimary
                )
            }
            .buttonStyle(.plain)

            // 3. AI Smart Culling Shortcut
            floatingActionButton(
                icon: "sparkles",
                label: "AI筛选",
                tint: VeyoTheme.accent
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpenSmartFilter()
            }

            // 4. Jump straight to Develop
            floatingActionButton(
                icon: "slider.horizontal.3",
                label: "调色",
                tint: VeyoTheme.textPrimary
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
                tint: .red
            ) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                deletingTarget = item
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.35), radius: 12, y: 4)
    }

    private func floatingActionButton(
        icon: String,
        label: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            floatingButtonVisual(icon: icon, label: label, tint: tint)
        }
        .buttonStyle(.plain)
    }

    private func floatingButtonVisual(icon: String, label: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 30)
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(VeyoTheme.textPrimary.opacity(0.92))
        }
        .frame(width: 44)
        .contentShape(Rectangle())
    }

    private func advanceSelectionBeforeRemoving(_ removingID: UUID) {
        guard let idx = displayedItems.firstIndex(where: { $0.id == removingID }) else { return }
        if idx + 1 < displayedItems.count {
            currentItemID = displayedItems[idx + 1].id
        } else if idx - 1 >= 0 {
            currentItemID = displayedItems[idx - 1].id
        } else {
            currentItemID = nil
        }
    }
}

private struct ScreeningPhotoSlideView: View {
    @Bindable var viewModel: DarkroomViewModel
    let item: MediaBinItem

    @State private var loadedImage: UIImage?

    var body: some View {
        ZStack {
            VeyoTheme.canvas
            if let image = loadedImage ?? viewModel.thumbnails[item.id] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(VeyoTheme.accent)
            }
        }
        .task(id: item.id) {
            loadedImage = await viewModel.loadScreeningPhotoImage(for: item, maxDimension: 1800)
        }
    }
}

// MARK: - 2. Video Screening Deck (Highlight In/Out Marking + ±15s Lossless Slimming + 3-Tier Delete)

private struct VideoScreeningDeckView: View {
    @Bindable var viewModel: DarkroomViewModel
    let items: [MediaBinItem]

    @State private var currentIndex: Int = 0
    @State private var player: AVPlayer?
    @State private var isPlaying: Bool = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 1
    @State private var pendingInSeconds: Double?
    @State private var timeObserverToken: Any?
    @State private var isShowingCleanupDialog: Bool = false

    private var currentItem: MediaBinItem? {
        guard !items.isEmpty else { return nil }
        let safeIdx = min(max(0, currentIndex), items.count - 1)
        return items[safeIdx]
    }

    private var currentHighlights: [VideoHighlightSegment] {
        guard let item = currentItem else { return [] }
        return viewModel.videoHighlights(for: item.id)
    }

    private var plannedMergedRanges: [VideoHighlightMergedRange] {
        VideoHighlightPlanner.planSlimmedSegments(
            highlights: currentHighlights,
            assetDuration: duration,
            handleSeconds: VideoHighlightPlanner.defaultHandleSeconds
        )
    }

    var body: some View {
        VStack(spacing: 10) {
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

                // Highlight Timeline Bar & Marking Controls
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

    private func highlightMarkingDock(for item: MediaBinItem) -> some View {
        let savingsPct = Int((VideoHighlightPlanner.estimatedSpaceSavingsRatio(mergedRanges: plannedMergedRanges, assetDuration: duration) * 100).rounded())

        return VStack(alignment: .leading, spacing: 8) {
            // Visual timeline showing ±15s handle buffers (translucent) + exact highlights (solid accent)
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let safeDur = max(0.1, duration)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(VeyoTheme.controlSurface)
                        .frame(height: 10)

                    // ±15s buffered windows
                    ForEach(plannedMergedRanges) { merged in
                        let x = (merged.paddedStart / safeDur) * width
                        let w = max(4, (merged.paddedDurationSeconds / safeDur) * width)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(VeyoTheme.accent.opacity(0.28))
                            .frame(width: w, height: 10)
                            .offset(x: x)
                    }

                    // Exact marked highlights
                    ForEach(currentHighlights) { seg in
                        let x = (seg.startSeconds / safeDur) * width
                        let w = max(4, (seg.durationSeconds / safeDur) * width)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(VeyoTheme.accent)
                            .frame(width: w, height: 10)
                            .offset(x: x)
                    }

                    // Pending In marker
                    if let inSec = pendingInSeconds {
                        let x = (inSec / safeDur) * width
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 2.5, height: 16)
                            .offset(x: x)
                    }

                    // Playhead
                    let playX = min(width - 2, max(0, (currentTime / safeDur) * width))
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2.5, height: 18)
                        .offset(x: playX)
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(1, max(0, value.location.x / width))
                            seek(to: frac * safeDur)
                        }
                )
            }
            .frame(height: 22)

            HStack(spacing: 8) {
                Text(formatTime(currentTime))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)

                Button("-5s") { seek(to: max(0, currentTime - 5)) }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())

                Button("+5s") { seek(to: min(duration, currentTime + 5)) }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())

                Spacer()

                if let inSec = pendingInSeconds {
                    Text("入点 \(formatTime(inSec))")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(.yellow)
                }

                Button {
                    // Quick ±5s highlight around current playhead
                    let s = max(0, currentTime - 5)
                    let e = min(duration, currentTime + 5)
                    viewModel.addVideoHighlight(clipID: item.id, start: s, end: e)
                } label: {
                    Label("快标 ±5s", systemImage: "bolt.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(VeyoTheme.textPrimary)

            // Marked highlight chips + space-savings summary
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
                            HStack(spacing: 5) {
                                Button {
                                    seek(to: seg.startSeconds)
                                } label: {
                                    Text("高光\(idx + 1) \(formatTime(seg.startSeconds))–\(formatTime(seg.endSeconds))")
                                        .font(.caption2.monospacedDigit().weight(.medium))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    viewModel.removeVideoHighlight(clipID: item.id, highlightID: seg.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(VeyoTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                            .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.45), lineWidth: 1))
                        }
                    }
                }
            } else {
                Text("点右侧「高光入点」→ 播到结尾点「记高光」，或直接点「快标 ±5s」标记精彩片段；删视频时可选择仅保留高光并前后自动留 15s 缓冲。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textMuted)
            }
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private func commitHighlightOut(for item: MediaBinItem) {
        if let inSec = pendingInSeconds {
            let start = min(inSec, currentTime)
            let end = max(inSec, currentTime)
            if (end - start) >= VideoHighlightPlanner.minimumHighlightDuration {
                viewModel.addVideoHighlight(clipID: item.id, start: start, end: end)
                pendingInSeconds = nil
                return
            }
        }
        // Fallback when Out tapped without prior In: mark [current - 5s, current + 5s]
        let s = max(0, currentTime - 5)
        let e = min(duration, currentTime + 5)
        viewModel.addVideoHighlight(clipID: item.id, start: s, end: e)
        pendingInSeconds = nil
    }

    private func switchVideo(offset: Int) {
        let next = min(max(0, currentIndex + offset), max(0, items.count - 1))
        guard next != currentIndex else { return }
        teardownPlayer()
        pendingInSeconds = nil
        currentIndex = next
    }

    private func loadCurrentVideoPlayer() async {
        teardownPlayer()
        guard let item = currentItem else { return }
        guard let url = await viewModel.resolvePlayableVideoURL(for: item) else { return }
        let asset = AVURLAsset(url: url)
        let loadedDuration = (try? await asset.load(.duration).seconds) ?? item.metadata?.durationSeconds ?? 1.0
        duration = max(0.5, loadedDuration.isFinite ? loadedDuration : 1.0)
        currentTime = 0
        pendingInSeconds = nil

        let avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        let token = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            MainActor.assumeIsolated {
                let sec = time.seconds
                if sec.isFinite {
                    self.currentTime = sec
                }
            }
        }
        self.timeObserverToken = token
        self.player = avPlayer
    }

    private func teardownPlayer() {
        if let token = timeObserverToken, let p = player {
            p.removeTimeObserver(token)
        }
        timeObserverToken = nil
        player?.pause()
        player = nil
        isPlaying = false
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

    private func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), duration)
        currentTime = clamped
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
