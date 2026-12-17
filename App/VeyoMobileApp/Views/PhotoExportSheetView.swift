import SwiftUI
import VeyoMobileCore

struct PhotoExportSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var isShowingShareSheet = false

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.22)

    var body: some View {
        NavigationStack {
            Form {
                Section("照片格式") {
                    Picker("导出格式", selection: $viewModel.photoExportFormat) {
                        ForEach(PhotoExportFormat.allCases) { fmt in
                            Text(fmt.title).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(viewModel.isExporting)

                    Text(viewModel.photoExportFormat.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("输出规格") {
                    HStack {
                        Text("预计分辨率")
                        Spacer()
                        Text(expectedDimensionsLabel)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if viewModel.activePhotoProxy?.decodeMode == .embeddedPreviewFallback {
                        Label("当前机身格式暂由内嵌预览导出", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if viewModel.isExporting {
                    Section("渲染进度") {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("正在 GPU 全分辨率渲染并保留 EXIF...")
                                .font(.subheadline)
                        }
                    }
                }

                if let exportedURL = viewModel.exportedPhotoURL {
                    Section("导出完成") {
                        if let dims = viewModel.exportedPhotoDimensions {
                            let sizeStr = ByteCountFormatter.string(fromByteCount: viewModel.exportedPhotoSizeBytes, countStyle: .file)
                            Label("\(dims) · \(sizeStr)", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                                .font(.subheadline.weight(.medium))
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
                            .foregroundStyle(.secondary)
                    }
                }

                if let err = viewModel.exportErrorMessage {
                    Section {
                        Text(err)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("导出全分辨率照片")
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
                        .tint(accent)
                    }
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                if let url = viewModel.exportedPhotoURL {
                    ShareSheetView(items: [url])
                }
            }
        }
    }

    private var expectedDimensionsLabel: String {
        guard let dims = viewModel.rotatedPhotoDimensions() else { return "--" }
        let out = viewModel.photoGrade.crop.croppedDimensions(sourceWidth: dims.width, sourceHeight: dims.height)
        return "\(out.width) × \(out.height)"
    }
}
