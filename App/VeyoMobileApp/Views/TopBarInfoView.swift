import SwiftUI
import VeyoMobileCore

struct TopBarInfoView: View {
    let projectName: String
    @Binding var activeTab: WorkspaceTab
    let availableTabs: [WorkspaceTab]
    let itemCount: Int
    let canExport: Bool
    let showSmartFilter: Bool
    let onBackToProjects: () -> Void
    let onImportFiles: () -> Void
    let onImportPhotos: () -> Void
    let onOpenSmartFilter: () -> Void
    let onExport: () -> Void

    @Namespace private var workspaceTabNamespace

    var body: some View {
        VStack(spacing: 8) {
            // Row 1: ← 相册 + Project Name | 智能筛选 + 导入 + 导出
            HStack(spacing: 8) {
                Button(action: onBackToProjects) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                        Text("相册")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                Text(projectName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if showSmartFilter {
                    Button(action: onOpenSmartFilter) {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                            Text("智能筛选")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    Button(action: onImportFiles) {
                        Label("文件夹 / 照片与影片 (USB-C 原地直读)", systemImage: "folder.badge.plus")
                    }
                    Button(action: onImportPhotos) {
                        Label("系统相册 (零拷贝关联)", systemImage: "photo.on.rectangle")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill")
                        Text("导入")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }

                if activeTab == .develop || activeTab == .workspace {
                    Button(action: onExport) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                            Text("导出")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(canExport ? VeyoTheme.onAccent : VeyoTheme.textMuted)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            canExport ? VeyoTheme.accent : VeyoTheme.controlSurface,
                            in: Capsule()
                        )
                    }
                    .disabled(!canExport)
                }
            }

            // Row 2: Media Bin | Develop | Workspace | Export Switcher + Clip Count
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(availableTabs) { tab in
                            let isSelected = activeTab == tab
                            Button {
                                withAnimation(.developPanelSpring) {
                                    activeTab = tab
                                }
                            } label: {
                                Text(tab.displayName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background {
                                        if isSelected {
                                            Capsule()
                                                .fill(VeyoTheme.activePill)
                                                .matchedGeometryEffect(id: "workspaceTabPill", in: workspaceTabNamespace)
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

                Spacer(minLength: 2)

                Text("\(itemCount) 项")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.surface, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(VeyoTheme.border, lineWidth: 1)
                    )
            }
        }
    }
}
