import SwiftUI
import VeyoMobileCore

struct LANSyncSheetView: View {
    @ObservedObject var lanSync: MobileLANSyncManager
    let projects: [VeyoProject]
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPeerID: String?
    @State private var isLoadingPreview: Bool = false
    @State private var activeDiffPreview: LANSyncDiffPreview?
    @State private var previewTargetProject: VeyoProject?
    @State private var previewTargetPeer: MobileLANSyncPeer?

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private var selectedPeer: MobileLANSyncPeer? {
        if let selectedPeerID,
           let match = lanSync.discoveredPeers.first(where: { $0.id == selectedPeerID }) {
            return match
        }
        return lanSync.discoveredPeers.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    statusBanner

                    if lanSync.isSyncing || isLoadingPreview {
                        progressBanner
                    } else if let status = lanSync.statusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(VeyoTheme.textPrimary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    }

                    if let error = lanSync.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(VeyoTheme.textPrimary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    }

                    if lanSync.discoveredPeers.isEmpty {
                        emptyPeersCard
                    } else {
                        onlineDevicesSection

                        if let peer = selectedPeer {
                            peerActionPanel(peer)
                        }
                    }
                }
                .padding(16)
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("多设备同步中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        lanSync.refreshPeers()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(lanSync.isSyncing || isLoadingPreview)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                lanSync.start()
                lanSync.refreshPeers()
                syncSelectedPeerFallback()
            }
            .onChange(of: lanSync.discoveredPeers) { _, _ in
                syncSelectedPeerFallback()
            }
            .sheet(
                isPresented: Binding(
                    get: { activeDiffPreview != nil },
                    set: { if !$0 { clearPreviewState() } }
                )
            ) {
                if let preview = activeDiffPreview,
                   let project = previewTargetProject,
                   let peer = previewTargetPeer {
                    SyncDiffPreviewSheet(
                        preview: preview,
                        onCancel: { clearPreviewState() },
                        onConfirm: {
                            clearPreviewState()
                            Task {
                                if preview.remoteHasProject {
                                    await lanSync.bidirectionalSyncProject(project, with: peer)
                                } else {
                                    await lanSync.pushProject(project, to: peer)
                                }
                            }
                        }
                    )
                    .presentationDetents([.height(410)])
                    .presentationDragIndicator(.visible)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func syncSelectedPeerFallback() {
        if let selectedPeerID,
           lanSync.discoveredPeers.contains(where: { $0.id == selectedPeerID }) {
            return
        }
        selectedPeerID = lanSync.discoveredPeers.first?.id
    }

    private func clearPreviewState() {
        activeDiffPreview = nil
        previewTargetProject = nil
        previewTargetPeer = nil
    }

    private func formattedSyncTime(_ date: Date?) -> String {
        guard let date else { return "尚未同步" }
        return "上次同步：" + Self.relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(lanSync.isListening ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(lanSync.isListening ? "多设备服务已就绪：\(lanSync.deviceName)" : "正在开启局域网广播…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("支持 iPhone ↔ Mac ↔ Windows 分设备记账与字段级增量合并，星标、调色与预设墓碑互不覆盖。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            Spacer()
            if lanSync.isSyncing || isLoadingPreview {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var progressBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(VeyoTheme.accent)
                Text(isLoadingPreview ? "正在计算差异预览…" : (lanSync.statusMessage ?? "正在同步…"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if !isLoadingPreview, let progress = lanSync.syncProgress {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                }
            }
            if !isLoadingPreview, let progress = lanSync.syncProgress {
                ProgressView(value: progress)
                    .tint(VeyoTheme.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VeyoTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    private var emptyPeersCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: LANSyncPlatform.macOS.systemImage)
                Image(systemName: "iphone")
                Image(systemName: LANSyncPlatform.windows.systemImage)
            }
            .font(.system(size: 26, weight: .light))
            .foregroundStyle(VeyoTheme.textSecondary)

            Text("暂未发现同一局域网下的电脑")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("请确保 iPhone 与 Mac / Windows 连在同一个 Wi-Fi（或开启个人热点），并在电脑端打开 Veyo。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private var onlineDevicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("在线电脑（\(lanSync.discoveredPeers.count)）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                Spacer()
                Text("点击选择目标设备")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textMuted)
            }

            VStack(spacing: 8) {
                ForEach(lanSync.discoveredPeers) { peer in
                    let isSelected = selectedPeer?.id == peer.id
                    let lastSync = lanSync.lastSyncDate(for: peer, in: projects)
                    Button {
                        selectedPeerID = peer.id
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: peer.platform.systemImage)
                                .font(.title3)
                                .foregroundStyle(isSelected ? VeyoTheme.accent : .green)
                                .frame(width: 30)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(peer.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .lineLimit(1)

                                    Text(peer.platform.displayName)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(VeyoTheme.controlSurface, in: Capsule())
                                }

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(peer.connectionState == .reconnecting ? Color.orange : Color.green)
                                        .frame(width: 6, height: 6)
                                    Text("\(peer.connectionState == .reconnecting ? "重连中…" : "在线") · \(formattedSyncTime(lastSync))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(peer.connectionState == .reconnecting ? .orange : VeyoTheme.textSecondary)
                                }
                            }

                            Spacer()

                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textMuted)
                        }
                        .padding(12)
                        .background(
                            isSelected ? VeyoTheme.accent.opacity(0.12) : VeyoTheme.surface,
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isSelected ? VeyoTheme.accent.opacity(0.6) : VeyoTheme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func peerActionPanel(_ peer: MobileLANSyncPeer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: peer.platform.systemImage)
                    .font(.headline)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("\(peer.platform.displayName) · \(formattedSyncTime(lanSync.lastSyncDate(for: peer, in: projects)))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
            }

            Button {
                Task { await lanSync.pullFullAlbum(from: peer) }
            } label: {
                Label("一键拉取并统一 \(peer.platform.shortTag) 相册", systemImage: "arrow.down.circle.fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(VeyoTheme.accent)
            .disabled(lanSync.isSyncing || isLoadingPreview)

            HStack(spacing: 8) {
                Button {
                    Task { await lanSync.pullProjectWithPreviews(from: peer) }
                } label: {
                    Label("仅拉取预览图", systemImage: "photo.on.rectangle.angled")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(lanSync.isSyncing || isLoadingPreview)

                Button {
                    Task { await lanSync.syncPresetsWithPeer(peer) }
                } label: {
                    Label("同步预设", systemImage: "slider.horizontal.2.square.on.square")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(lanSync.isSyncing || isLoadingPreview)
            }

            Button {
                Task { await lanSync.syncPersonalModelsWithPeer(peer) }
            } label: {
                Label("同步个人风格模型（跨端 AI 权重）", systemImage: "sparkles.rectangle.stack")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(lanSync.isSyncing || isLoadingPreview)

            Divider()

            Text("相册差异预览 / 同步到 \(peer.name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

            if projects.isEmpty {
                Text("暂无可同步的相册")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
            } else {
                ForEach(projects) { project in
                    projectSyncRow(project, peer: peer)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func projectSyncRow(_ project: VeyoProject, peer: MobileLANSyncPeer) -> some View {
        let isMatchedOnPeer = lanSync.isProjectMatched(project, on: peer)
        let ledger = project.deviceSyncLedgers[peer.id]
        let isPending = project.hasLocalChangesSinceSync(for: peer.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(project.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .lineLimit(1)

                        if isMatchedOnPeer {
                            Text("\(peer.platform.shortTag) 已打开")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        Text("\(project.entries.count) 项素材")
                        Text("·")
                        if let syncedAt = ledger?.lastSyncedAt {
                            Text(isPending ? "待同步（\(formattedSyncTime(syncedAt))）" : formattedSyncTime(syncedAt))
                                .foregroundStyle(isPending ? .orange : VeyoTheme.textSecondary)
                        } else {
                            Text("尚未与此设备同步")
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        isLoadingPreview = true
                        let preview = await lanSync.fetchSyncDiffPreview(for: project, with: peer)
                        isLoadingPreview = false
                        if let preview {
                            previewTargetProject = project
                            previewTargetPeer = peer
                            activeDiffPreview = preview
                        }
                    }
                } label: {
                    Label("推送前差异预览", systemImage: "doc.text.magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(lanSync.isSyncing || isLoadingPreview)

                if isMatchedOnPeer {
                    Button {
                        Task { await lanSync.bidirectionalSyncProject(project, with: peer) }
                    } label: {
                        Label("双向同步", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(lanSync.isSyncing || isLoadingPreview)
                } else {
                    Button {
                        Task { await lanSync.pushProject(project, to: peer) }
                    } label: {
                        Label("发送到 \(peer.platform.shortTag)", systemImage: "paperplane.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(VeyoTheme.accent)
                    .disabled(lanSync.isSyncing || isLoadingPreview)
                }
            }
        }
        .padding(10)
        .background(VeyoTheme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct SyncDiffPreviewSheet: View {
    let preview: LANSyncDiffPreview
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: preview.peerPlatform.systemImage)
                        .font(.title2)
                        .foregroundStyle(VeyoTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preview.projectName)
                            .font(.headline)
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("目标设备：\(preview.peerName)（\(preview.peerPlatform.displayName)）")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                }

                if !preview.remoteHasProject {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(VeyoTheme.accent)
                        Text("对方尚无此相册，确认后将完整推送本地 \(preview.pushItemCount) 项索引与编辑参数。")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textPrimary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(VeyoTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    LazyVGrid(
                        columns: [GridItem(.flexible()), GridItem(.flexible())],
                        spacing: 10
                    ) {
                        diffMetricCard(
                            title: "将推送到电脑",
                            value: "\(preview.pushItemCount)",
                            icon: "arrow.up.circle.fill",
                            tint: VeyoTheme.accent
                        )
                        diffMetricCard(
                            title: "将拉取到手机",
                            value: "\(preview.pullItemCount)",
                            icon: "arrow.down.circle.fill",
                            tint: .green
                        )
                        diffMetricCard(
                            title: "仅星标 / 调色更新",
                            value: "\(preview.ratingOnlyPullCount) / \(preview.gradePullCount)",
                            icon: "slider.horizontal.3",
                            tint: VeyoTheme.textSecondary
                        )
                        diffMetricCard(
                            title: "潜在冲突",
                            value: "\(preview.conflictCount)",
                            icon: "exclamationmark.triangle.fill",
                            tint: preview.conflictCount > 0 ? .orange : .green
                        )
                    }

                    HStack(spacing: 12) {
                        Text("仅手机端：\(preview.localOnlyCount) 项")
                        Text("·")
                        Text("仅电脑端：\(preview.remoteOnlyCount) 项")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(VeyoTheme.textSecondary)

                    if preview.conflictCount > 0 && !preview.sampleConflictFilenames.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("冲突将按「星标 / 调色各自最新时间戳」自动合并：")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text(preview.sampleConflictFilenames.joined(separator: "、"))
                                .font(.caption2.monospaced())
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .lineLimit(2)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                Spacer()

                HStack(spacing: 10) {
                    Button("取消") {
                        onCancel()
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                    Button {
                        onConfirm()
                    } label: {
                        Text(preview.remoteHasProject ? "确认双向同步" : "确认推送")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(preview.remoteHasProject ? .green : VeyoTheme.accent)
                }
            }
            .padding(16)
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("推送前差异预览")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }

    private func diffMetricCard(title: String, value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(VeyoTheme.textPrimary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 10))
    }
}
