import SafariServices
import SwiftUI
import VeyoMobileCore

private enum HomeRootTab: String, CaseIterable, Identifiable, Sendable {
    case inspiration
    case develop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inspiration: "灵感"
        case .develop: "实际开发"
        }
    }

    var systemImage: String {
        switch self {
        case .inspiration: "sparkles.rectangle.stack"
        case .develop: "slider.horizontal.3"
        }
    }

    var activeSystemImage: String {
        switch self {
        case .inspiration: "sparkles.rectangle.stack.fill"
        case .develop: "slider.horizontal.3"
        }
    }
}

private struct InspirationBookmark: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let englishTitle: String
    let category: String
    let subtitle: String
    let domain: String
    let url: URL
    let usesNatGeoFrame: Bool

    static let curatedDefaults: [InspirationBookmark] = [
        InspirationBookmark(
            id: "national-geographic-photography",
            title: "国家地理杂志",
            englishTitle: "National Geographic",
            category: "视觉杂志",
            subtitle: "自然风光、人文纪实与经典叙事构图，日常积累光影与色彩审美。",
            domain: "nationalgeographic.com/photography",
            url: URL(string: "https://www.nationalgeographic.com/photography")!,
            usesNatGeoFrame: true
        )
    ]
}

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

private enum InspirationSubTab: String, CaseIterable, Identifiable {
    case templates = "智慧模板"
    case assetHub = "素材库"
    case bookmarks = "灵感书签"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .templates: "wand.and.stars"
        case .assetHub: "square.stack.3d.up"
        case .bookmarks: "book.pages"
        }
    }

    var badgeLabel: String {
        switch self {
        case .templates: "一键套用"
        case .assetHub: "云端同步"
        case .bookmarks: "内置浏览"
        }
    }

    var badgeIcon: String {
        switch self {
        case .templates: "wand.and.stars"
        case .assetHub: "externaldrive.badge.icloud"
        case .bookmarks: "safari"
        }
    }
}

struct ProjectsHomeView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var activeRootTab: HomeRootTab = .develop
    @State private var activeInspirationSubTab: InspirationSubTab = .templates
    @State private var activeFilter: ProjectHomeFilter = .all
    @State private var isShowingCreateSheet = false
    @State private var renamingProject: VeyoProject?
    @State private var deletingProject: VeyoProject?
    @State private var handoffProject: VeyoProject?
    @State private var isShowingLANSyncSheet = false
    @State private var activeSafariBookmark: InspirationBookmark?
    @State private var isShowingCamera = false
    @State private var isShowingCanonMonitor = false
    @State private var isShowingAIGovernanceSheet = false
    @ObservedObject private var lanSync: MobileLANSyncManager
    @Namespace private var filterPillNamespace
    @Namespace private var inspirationSubTabNamespace
    @Namespace private var bottomTabNamespace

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
        VStack(spacing: 0) {
            Group {
                switch activeRootTab {
                case .inspiration:
                    inspirationHomeContent
                case .develop:
                    developHomeContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            homeBottomTabBar
        }
        .sheet(isPresented: $isShowingCreateSheet) {
            CreateProjectSheet(initialMode: defaultCreateMode) { validName, selectedMode in
                viewModel.createAndOpenProject(name: validName, workflowMode: selectedMode)
            }
            .presentationDetents([.height(410)])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $renamingProject) { project in
            ProjectNameSheet(
                title: "重命名相册",
                confirmLabel: "保存",
                initialName: project.name
            ) { validName in
                viewModel.renameProject(id: project.id, newName: validName)
            }
            .presentationDetents([.height(270)])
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
        .sheet(isPresented: $isShowingAIGovernanceSheet) {
            AIPrivacyGovernanceSheetView(governance: viewModel.aiGovernance)
        }
        .fullScreenCover(item: $activeSafariBookmark) { bookmark in
            InAppSafariView(url: bookmark.url)
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            VeyoCameraView(viewModel: viewModel, controller: viewModel.cameraController)
        }
        .fullScreenCover(isPresented: $isShowingCanonMonitor) {
            CanonMonitorView(viewModel: viewModel)
        }
        .onAppear {
            lanSync.start()
        }
        .task {
            // Gently pre-configure the camera graph during splash/settle (sensor stays OFF, zero green dot).
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            viewModel.prewarmCameraIfAuthorized()
        }
        .alert("删除相册索引？", isPresented: Binding(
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

    private var developHomeContent: some View {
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
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private var inspirationHomeContent: some View {
        VStack(spacing: 10) {
            inspirationHeaderBar
                .padding(.horizontal, 16)
                .padding(.top, 6)

            // Unified 3-way segmented pill: 智慧模板 | 素材库 | 灵感书签
            HStack(spacing: 3) {
                ForEach(InspirationSubTab.allCases) { tab in
                    let isSelected = activeInspirationSubTab == tab
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            activeInspirationSubTab = tab
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(VeyoTheme.accent)
                                    .matchedGeometryEffect(id: "inspirationSubTabPill", in: inspirationSubTabNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(VeyoTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            .padding(.horizontal, 16)

            Group {
                switch activeInspirationSubTab {
                case .templates:
                    SmartTemplatesView(viewModel: viewModel)
                case .assetHub:
                    AssetHubView(viewModel: viewModel, showsEmbeddedHeader: false)
                case .bookmarks:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("精选视觉杂志")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .padding(.horizontal, 2)

                            LazyVStack(spacing: 12) {
                                ForEach(InspirationBookmark.curatedDefaults) { bookmark in
                                    inspirationBookmarkCard(bookmark)
                                }
                            }

                            Text("点击后将在应用内原生 Safari 打开，浏览完毕点左上角「完成」即可无缝返回。")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textMuted)
                                .padding(.top, 4)
                                .padding(.horizontal, 2)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var inspirationHeaderBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image("VeyoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text("微影 · 灵感")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
            }

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: activeInspirationSubTab.badgeIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                Text(activeInspirationSubTab.badgeLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(VeyoTheme.surface, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
        }
        .frame(minHeight: 40)
    }

    private func inspirationBookmarkCard(_ bookmark: InspirationBookmark) -> some View {
        Button {
            activeSafariBookmark = bookmark
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(VeyoTheme.canvas)

                    if bookmark.usesNatGeoFrame {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .stroke(Color(hex: 0xFFCC00), lineWidth: 3)
                            .frame(width: 20, height: 28)
                    } else {
                        Image(systemName: "book.pages.fill")
                            .font(.title3)
                            .foregroundStyle(VeyoTheme.accent)
                    }
                }
                .frame(width: 56, height: 56)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(bookmark.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)

                        Text(bookmark.category)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                    }

                    Text(bookmark.subtitle)
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                            .font(.system(size: 10))
                        Text(bookmark.domain)
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(VeyoTheme.textMuted)
                }

                Spacer(minLength: 4)

                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                    .frame(width: 30, height: 30)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var homeBottomTabBar: some View {
        HStack(spacing: 12) {
            // Left: Unified Inspiration Hub (Templates + Asset Hub + Bookmarks)
            homeTabButton(.inspiration)
                .frame(maxWidth: .infinity)

            // Center: Symmetric Elevated Camera Shutter Pill
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                // Overlap AVFoundation hardware spin-up with the fullScreenCover slide-up animation.
                viewModel.cameraController.prepareForImmediatePresentation()
                isShowingCamera = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text("相机")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(VeyoTheme.accent, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: VeyoTheme.accent.opacity(0.32), radius: 10, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开微影相机")

            // Right: Symmetric Actual Develop Workspace
            homeTabButton(.develop)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            VeyoTheme.surface.opacity(0.96)
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VeyoTheme.border.opacity(0.85))
                .frame(height: 0.75)
        }
    }

    private func homeTabButton(_ tab: HomeRootTab) -> some View {
        let isSelected = activeRootTab == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                activeRootTab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? tab.activeSystemImage : tab.systemImage)
                    .font(.system(size: 14, weight: .semibold))
                Text(tab.title)
                    .font(.system(size: 12, weight: isSelected ? .bold : .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background {
                if isSelected {
                    Capsule()
                        .fill(VeyoTheme.accent.opacity(0.14))
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.30), lineWidth: 0.8))
                        .matchedGeometryEffect(id: "homeBottomTabPill", in: bottomTabNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image("VeyoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text("微影")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)

                DevelopModeSwitchPill(
                    mode: viewModel.developExperienceMode,
                    isCompact: true
                ) { mode in
                    viewModel.setDevelopExperienceMode(mode)
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isShowingCanonMonitor = true
                } label: {
                    Label("佳能无线监看与遥控", systemImage: "video.badge.waveform")
                }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.isShowingDJICameraHub = true
                } label: {
                    Label("DJI Action 5 Pro 遥控与导片", systemImage: "camera.metering.center.weighted")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "video.badge.waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("相机")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(
                    Capsule().stroke(VeyoTheme.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Button {
                isShowingLANSyncSheet = true
            } label: {
                let onlineCount = lanSync.discoveredPeers.count
                HStack(spacing: 4) {
                    Circle()
                        .fill(onlineCount == 0 ? VeyoTheme.textMuted : Color.green)
                        .frame(width: 6, height: 6)
                    Text(onlineCount == 0 ? "同步" : "同步 \(onlineCount)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    onlineCount == 0 ? VeyoTheme.surface : Color.green.opacity(0.16),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(onlineCount == 0 ? VeyoTheme.border : Color.green.opacity(0.35), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isShowingAIGovernanceSheet = true
            } label: {
                Image(systemName: viewModel.aiGovernance.isGranted(.localStyleTraining) ? "shield.checkered" : "shield.lefthalf.filled")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(viewModel.aiGovernance.activeLagWarningBanner != nil ? Color.orange : VeyoTheme.textPrimary)
                    .frame(width: 30, height: 30)
                    .background(VeyoTheme.surface, in: Circle())
                    .overlay(
                        Circle().stroke(
                            viewModel.aiGovernance.activeLagWarningBanner != nil ? Color.orange.opacity(0.6) : VeyoTheme.border,
                            lineWidth: 1
                        )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI 隐私与算力保护设置")

            Button {
                isShowingCreateSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("新建")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 12)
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
                Text("请先新建相册再导入素材")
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
                Label("新建相册", systemImage: "folder.badge.plus")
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
            Text("暂无\(activeFilter.displayName)相册")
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

    private struct ProjectSyncBadge: Identifiable {
        let id: String
        let platform: LANSyncPlatform
        let isOnline: Bool
        let isPending: Bool
    }

    private func projectSyncBadges(for project: VeyoProject) -> [ProjectSyncBadge] {
        var badgesByID: [String: ProjectSyncBadge] = [:]

        for (deviceID, record) in project.deviceSyncLedgers {
            guard record.platform.isDesktop else { continue }
            let isOnline = lanSync.discoveredPeers.contains { $0.id == deviceID }
            let isPending = project.hasLocalChangesSinceSync(for: deviceID)
            badgesByID[deviceID] = ProjectSyncBadge(
                id: deviceID,
                platform: record.platform,
                isOnline: isOnline,
                isPending: isPending
            )
        }

        for peer in lanSync.desktopPeers where lanSync.isProjectMatched(project, on: peer) {
            if let existing = badgesByID[peer.id] {
                badgesByID[peer.id] = ProjectSyncBadge(
                    id: existing.id,
                    platform: peer.platform,
                    isOnline: true,
                    isPending: existing.isPending
                )
            } else {
                badgesByID[peer.id] = ProjectSyncBadge(
                    id: peer.id,
                    platform: peer.platform,
                    isOnline: true,
                    isPending: project.hasLocalChangesSinceSync(for: peer.id)
                )
            }
        }

        if badgesByID.isEmpty && project.lastSyncedToMacAt != nil {
            badgesByID["legacy-mac"] = ProjectSyncBadge(
                id: "legacy-mac",
                platform: .macOS,
                isOnline: false,
                isPending: false
            )
        }

        return badgesByID.values.sorted { lhs, rhs in
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline }
            if lhs.platform != rhs.platform { return lhs.platform == .macOS }
            return lhs.id < rhs.id
        }
    }

    private func projectCard(_ project: VeyoProject) -> some View {
        let mode = project.workflowMode
        let syncBadges = projectSyncBadges(for: project)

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

                        if !syncBadges.isEmpty {
                            HStack(spacing: 5) {
                                ForEach(syncBadges.prefix(3)) { badge in
                                    let tint: Color = badge.isPending
                                        ? .orange
                                        : (badge.isOnline ? .green : VeyoTheme.accent)
                                    HStack(spacing: 3) {
                                        Image(systemName: badge.platform.systemImage)
                                            .font(.system(size: 8, weight: .semibold))
                                        Text("\(badge.platform.shortTag) · \(badge.isPending ? "待同步" : "已同步")")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .foregroundStyle(tint)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(tint.opacity(0.14), in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(tint.opacity(0.28), lineWidth: 0.75)
                                    )
                                }
                            }
                        }
                    }

                    Spacer(minLength: 4)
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
                    Label("删除相册索引", systemImage: "trash")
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

@MainActor
private final class CursorTextFieldController {
    weak var textField: UITextField?

    func insertAtCursor(_ text: String, fallbackBinding: Binding<String>) {
        guard let tf = textField else {
            fallbackBinding.wrappedValue += text
            return
        }
        if !tf.isFirstResponder {
            tf.becomeFirstResponder()
        }
        tf.insertText(text)
        fallbackBinding.wrappedValue = tf.text ?? ""
    }
}

private struct CursorInsertTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let controller: CursorTextFieldController
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.placeholder = placeholder
        tf.text = text
        tf.borderStyle = .roundedRect
        tf.returnKeyType = .done
        tf.clearButtonMode = .whileEditing
        tf.autocorrectionType = .no
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        tf.setContentHuggingPriority(.defaultHigh, for: .vertical)
        controller.textField = tf
        DispatchQueue.main.async {
            tf.becomeFirstResponder()
        }
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        controller.textField = uiView
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        if uiView.text != text && uiView.markedTextRange == nil {
            uiView.text = text
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        @objc func textDidChange(_ sender: UITextField) {
            let newValue = sender.text ?? ""
            if text.wrappedValue != newValue {
                text.wrappedValue = newValue
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            onSubmit()
            return true
        }
    }
}

private struct AlbumQuickDateBar: View {
    let onInsertToday: (String) -> Void

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var todayString: String {
        Self.formatter.string(from: Date())
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                onInsertToday(todayString)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("今日日期")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text(todayString)
                        .font(.caption2.monospaced())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(VeyoTheme.accent.opacity(0.35), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
        }
    }
}

private struct CreateProjectSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onConfirm: (String, ProjectWorkflowMode) -> Void

    @State private var draftName: String = ""
    @State private var selectedMode: ProjectWorkflowMode
    @State private var fieldController = CursorTextFieldController()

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

                VStack(alignment: .leading, spacing: 8) {
                    CursorInsertTextField(
                        placeholder: "请输入相册名称（必填）",
                        text: $draftName,
                        controller: fieldController,
                        onSubmit: submitIfValid
                    )
                    .frame(height: 36)

                    AlbumQuickDateBar { today in
                        fieldController.insertAtCursor(today, fallbackBinding: $draftName)
                    }
                }

                Button {
                    submitIfValid()
                } label: {
                    Text("建立\(selectedMode.displayName)相册")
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
            .navigationTitle("新建相册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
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
    @State private var fieldController = CursorTextFieldController()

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
                Text("相册仅保存零拷贝来源索引与调色参数，不复制原片。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)

                VStack(alignment: .leading, spacing: 8) {
                    CursorInsertTextField(
                        placeholder: "请输入相册名称（必填）",
                        text: $draftName,
                        controller: fieldController,
                        onSubmit: submitIfValid
                    )
                    .frame(height: 36)

                    AlbumQuickDateBar { today in
                        fieldController.insertAtCursor(today, fallbackBinding: $draftName)
                    }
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
                    Text("当前相册还没有任何素材，先导入并挑片/调色后再导出。")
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

private struct InAppSafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        config.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: config)
        controller.preferredBarTintColor = UIColor(red: 0x18 / 255.0, green: 0x1B / 255.0, blue: 0x1D / 255.0, alpha: 1.0)
        controller.preferredControlTintColor = UIColor(red: 0x0A / 255.0, green: 0xBA / 255.0, blue: 0xB5 / 255.0, alpha: 1.0)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
