import SwiftUI
import VeyoMobileCore

struct TopBarInfoView: View {
    let projectName: String
    @Binding var activeTab: WorkspaceTab
    let itemCount: Int
    let canExport: Bool
    let onBackToProjects: () -> Void
    let onImportFiles: () -> Void
    let onImportPhotos: () -> Void
    let onExport: () -> Void

    @Namespace private var workspaceTabNamespace

    var body: some View {
        VStack(spacing: 8) {
            // Row 1: ← 项目 + Project Name | 导入 + 导出
            HStack(spacing: 8) {
                Button(action: onBackToProjects) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                        Text("项目")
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

                if activeTab == .develop {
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

            // Row 2: Media Bin | Develop | Export Switcher + Clip Count
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(WorkspaceTab.allCases) { tab in
                        let isSelected = activeTab == tab
                        Button {
                            withAnimation(.developPanelSpring) {
                                activeTab = tab
                            }
                        } label: {
                            Text(tab.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 12)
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

                Spacer()

                Text("\(itemCount) 个素材")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 9)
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
