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
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)

                Text(projectName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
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
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.12), in: Capsule())
                }

                if activeTab == .develop {
                    Button(action: onExport) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                            Text("导出")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(canExport ? .black : .white.opacity(0.35))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            canExport ? Color(red: 0.96, green: 0.56, blue: 0.22) : Color.white.opacity(0.08),
                            in: Capsule()
                        )
                    }
                    .disabled(!canExport)
                }
            }

            // Row 2: Media Bin | Develop Switcher + Clip Count
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(WorkspaceTab.allCases) { tab in
                        let isSelected = activeTab == tab
                        Button {
                            activeTab = tab
                        } label: {
                            Text(tab.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isSelected ? .black : .white.opacity(0.75))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? Color(red: 0.96, green: 0.56, blue: 0.22) : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.09), in: Capsule())

                Spacer()

                Text("\(itemCount) 个素材")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.06), in: Capsule())
            }
        }
    }
}
