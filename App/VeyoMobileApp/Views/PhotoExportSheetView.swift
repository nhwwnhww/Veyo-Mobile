import SwiftUI
import VeyoMobileCore

struct PhotoExportSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var isShowingShareSheet = false
    @State private var isShowingExportSettings = false

    var body: some View {
        NavigationStack {
            Form {
                Section("快捷预设") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(ExportPresetKind.builtInPresets) { kind in
                                let active = viewModel.exportConfig.presetKind == kind
                                Button {
                                    withAnimation(.developPanelSpring) {
                                        viewModel.selectExportPresetKind(kind)
                                    }
                                } label: {
                                    Text(kind.shortTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(active ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            if viewModel.exportConfig.presetKind == .custom {
                                Text("自定义")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(VeyoTheme.onActivePill)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(VeyoTheme.activePill, in: Capsule())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .disabled(viewModel.isExporting)

                    Button {
                        isShowingExportSettings = true
                    } label: {
                        HStack {
                            Label("自定义导出设置", systemImage: "gearshape")
                            Spacer()
                            Text("格式 / 尺寸 / 色彩 / EXIF")
                                .font(.caption)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                    }
                    .disabled(viewModel.isExporting)
                }
                .listRowBackground(VeyoTheme.surface)

                Section("输出规格") {
                    HStack {
                        Text("格式与画质")
                        Spacer()
                        Text(viewModel.exportConfig.photoFormat.supportsCompressionQuality
                             ? "\(viewModel.exportConfig.photoFormat.shortTitle) · \(viewModel.exportConfig.photoQualityPercent)%"
                             : viewModel.exportConfig.photoFormat.title)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("预计分辨率")
                        Spacer()
                        Text(expectedDimensionsLabel)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("色彩与元数据")
                        Spacer()
                        Text("\(viewModel.exportConfig.photoColorSpace.displayName) · \(viewModel.exportConfig.preserveEXIF ? "保留 EXIF" : "已去 EXIF")")
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    if viewModel.activePhotoProxy?.decodeMode == .embeddedPreviewFallback {
                        Label("当前机身格式暂由内嵌预览导出", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.warningAmber)
                    }
                }
                .listRowBackground(VeyoTheme.surface)

                if viewModel.isExporting {
                    Section("渲染进度") {
                        HStack(spacing: 12) {
                            ProgressView()
                                .tint(VeyoTheme.accent)
                            Text("正在 GPU 渲染输出照片...")
                                .font(.subheadline)
                        }
                    }
                    .listRowBackground(VeyoTheme.surface)
                }

                if let exportedURL = viewModel.exportedPhotoURL {
                    Section("导出完成") {
                        if let dims = viewModel.exportedPhotoDimensions {
                            let sizeStr = ByteCountFormatter.string(fromByteCount: viewModel.exportedPhotoSizeBytes, countStyle: .file)
                            Label("\(dims) · \(sizeStr)", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(VeyoTheme.success)
                                .font(.subheadline.monospacedDigit().weight(.medium))
                        }

                        Button {
                            viewModel.saveExportedPhotoToPhotos()
                        } label: {
                            Label(
                                viewModel.savedToPhotosSuccess ? "已保存到系统相册" : "保存到系统相册 (Photos)",
                                systemImage: viewModel.savedToPhotosSuccess ? "checkmark.circle.fill" : "square.and.arrow.down"
                            )
                        }
                        .disabled(viewModel.savedToPhotosSuccess)

                        Button {
                            isShowingShareSheet = true
                        } label: {
                            Label("系统分享 / 发送", systemImage: "square.and.arrow.up")
                        }

                        Text(exportedURL.lastPathComponent)
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    .listRowBackground(VeyoTheme.surface)
                }

                if let err = viewModel.exportErrorMessage {
                    Section {
                        Text(err)
                            .foregroundStyle(VeyoTheme.destructive)
                            .font(.caption)
                    }
                    .listRowBackground(VeyoTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(VeyoTheme.canvas)
            .navigationTitle("导出照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(viewModel.isExporting ? "取消" : "关闭") {
                        viewModel.dismissPhotoExportSheet()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    if viewModel.exportedPhotoURL == nil {
                        Button("开始导出") {
                            viewModel.startPhotoExport()
                        }
                        .disabled(viewModel.isExporting)
                        .tint(VeyoTheme.accent)
                    }
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                if let url = viewModel.exportedPhotoURL {
                    ShareSheetView(items: [url])
                }
            }
            .sheet(isPresented: $isShowingExportSettings) {
                ExportSettingsSheetView(viewModel: viewModel)
            }
        }
    }

    private var expectedDimensionsLabel: String {
        guard let dims = viewModel.rotatedPhotoDimensions() else { return "--" }
        let cropped = viewModel.photoGrade.crop.croppedDimensions(sourceWidth: dims.width, sourceHeight: dims.height)
        let resized = viewModel.exportConfig.photoDimensionLimit.resolvedDimensions(
            sourceWidth: cropped.width,
            sourceHeight: cropped.height
        )
        return "\(resized.width) × \(resized.height)"
    }
}
