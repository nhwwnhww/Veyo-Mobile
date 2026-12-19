import SwiftUI
import VeyoMobileCore

struct LANSyncSheetView: View {
    @ObservedObject var lanSync: MobileLANSyncManager
    let projects: [VeyoProject]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    statusBanner

                    if lanSync.isSyncing {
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
                        ForEach(lanSync.discoveredPeers) { peer in
                            peerSection(peer)
                        }
                    }
                }
                .padding(16)
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("局域网双向同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        lanSync.refreshPeers()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(lanSync.isSyncing)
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
            }
        }
        .preferredColorScheme(.dark)
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(lanSync.isListening ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(lanSync.isListening ? "局域网服务已就绪：\(lanSync.deviceName)" : "正在开启局域网广播…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text("保持页面打开，可拉取 Mac 项目与 2048px 预览图、编辑参数，并双向同步自定义预设。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            Spacer()
            if lanSync.isSyncing {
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
                Text(lanSync.statusMessage ?? "正在同步…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let progress = lanSync.syncProgress {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                }
            }
            if let progress = lanSync.syncProgress {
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
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(VeyoTheme.textSecondary)
            Text("暂未发现同一局域网下的 Mac")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("请确保 iPhone 与 Mac 连在同一个 Wi-Fi（或开启个人热点），并在 Mac 上打开 Veyo 桌面端。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func peerSection(_ peer: MobileLANSyncPeer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "laptopcomputer")
                    .font(.headline)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("已在线 · 支持预览图拉取与双向同步")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
            }

            Button {
                Task { await lanSync.pullProjectWithPreviewsFromMac(peer) }
            } label: {
                Label("拉取 Mac 项目与预览图", systemImage: "photo.on.rectangle.angled")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(VeyoTheme.accent)
            .disabled(lanSync.isSyncing)

            HStack(spacing: 8) {
                Button {
                    Task { await lanSync.pullCurrentProjectFromMac(peer) }
                } label: {
                    Label("从 Mac 拉取编辑", systemImage: "arrow.down.circle")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(lanSync.isSyncing)

                Button {
                    Task { await lanSync.syncPresetsWithPeer(peer) }
                } label: {
                    Label("同步自定义预设", systemImage: "slider.horizontal.2.square.on.square")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(lanSync.isSyncing)
            }

            Divider()

            Text("项目一键同步 / 推送到 \(peer.name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

            if projects.isEmpty {
                Text("暂无可同步的项目")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
            } else {
                ForEach(projects) { project in
                    let isMatchedOnMac = peer.projects.contains {
                        $0.id == project.id || $0.name.caseInsensitiveCompare(project.name) == .orderedSame
                    }
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(project.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                if isMatchedOnMac {
                                    Text("Mac 已打开")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.16), in: Capsule())
                                }
                            }
                            Text("\(project.entries.count) 项素材")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                        Spacer()
                        if isMatchedOnMac {
                            Button {
                                Task { await lanSync.bidirectionalSyncProject(project, with: peer) }
                            } label: {
                                Label("一键双向同步", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .disabled(lanSync.isSyncing)
                        } else {
                            Button {
                                Task { await lanSync.pushProject(project, to: peer) }
                            } label: {
                                Label("发送到 Mac", systemImage: "paperplane.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(VeyoTheme.accent)
                            .disabled(lanSync.isSyncing)
                        }
                    }
                    .padding(10)
                    .background(VeyoTheme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }
}
