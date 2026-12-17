import SwiftUI
import VeyoMobileCore

struct ExportSheetView: View {
    @Bindable var viewModel: DarkroomViewModel
    @State private var isShowingShareSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let exportedURL = viewModel.exportedFileURL {
                    completedView(exportedURL: exportedURL)
                } else {
                    settingsAndProgressView
                }
            }
            .padding(20)
            .navigationTitle("导出 Rec.709 MP4")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(viewModel.isExporting ? "取消" : "关闭") {
                        viewModel.dismissExportSheet()
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let url = viewModel.exportedFileURL {
                ShareSheetView(items: [url])
            }
        }
    }

    private var settingsAndProgressView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("视频编码")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("视频编码", selection: $viewModel.exportPreset.codec) {
                    ForEach(ExportVideoCodec.allCases) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.isExporting)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("导出分辨率")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("导出分辨率", selection: $viewModel.exportPreset.resolution) {
                    ForEach(ExportResolution.allCases) { res in
                        Text(res.shortName).tag(res)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.isExporting)
            }

            HStack {
                Image(systemName: "checkmark.shield")
                    .foregroundStyle(.green)
                Text("输出标准 8-bit Rec.709 MP4（兼容微信 / 系统相册）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let progress = viewModel.exportProgress, viewModel.isExporting {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress.fraction)
                        .tint(.orange)
                    HStack {
                        Text("已完成 \(progress.framesCompleted) 帧")
                        Spacer()
                        Text("\(Int((progress.fraction * 100).rounded()))%")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            if let error = viewModel.exportErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Spacer(minLength: 4)

            Button {
                viewModel.startExport()
            } label: {
                Text(viewModel.isExporting ? "正在硬件加速导出…" : "开始导出 MP4")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(viewModel.isExporting)
        }
    }

    private func completedView(exportedURL: URL) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)

            VStack(spacing: 4) {
                Text("Rec.709 MP4 导出完成")
                    .font(.headline)
                Text(exportedURL.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if viewModel.savedToPhotosSuccess {
                Label("已保存到系统相册", systemImage: "photo.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            }

            if let error = viewModel.exportErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            VStack(spacing: 10) {
                Button {
                    viewModel.saveExportedVideoToPhotos()
                } label: {
                    Label("保存到系统相册", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(viewModel.savedToPhotosSuccess)

                Button {
                    isShowingShareSheet = true
                } label: {
                    Label("调用系统分享面板", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }

            Spacer(minLength: 4)
        }
    }
}
