import SwiftUI
import VeyoMobileCore

struct CRMStatusCardView: View {
    let status: CRMClipStatus
    let onLoadDetectedProxy: (URL) -> Void
    let onPickCompanionProxy: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "camera.aperture")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Canon Cinema RAW Light (.CRM)")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(status.metadata.filename)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }

                Divider().overlay(Color.white.opacity(0.12))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                    specCell("分辨率", "\(status.containerInfo.pixelWidth) × \(status.containerInfo.pixelHeight)")
                    specCell("帧率", String(format: "%.2f fps", status.containerInfo.nominalFrameRate))
                    specCell("位深 / 格式", "\(status.containerInfo.bitDepth)-bit · \(status.containerInfo.codecFourCC)")
                    specCell("总帧数 / 时长", "\(status.containerInfo.frameCount) 帧 · \(VideoClipMetadata.formatDuration(status.containerInfo.durationSeconds))")
                    specCell("相机机身", [status.containerInfo.cameraMake, status.containerInfo.cameraModel].compactMap { $0 }.joined(separator: " ").isEmpty ? "Canon" : [status.containerInfo.cameraMake, status.containerInfo.cameraModel].compactMap { $0 }.joined(separator: " "))
                    specCell("压缩引擎", status.containerInfo.compressorVersion ?? "Canon CRM")
                }

                if let proxyURL = status.companionProxyURL {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("检测到同目录伴随代理文件", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(proxyURL.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                        Button {
                            onLoadDetectedProxy(proxyURL)
                        } label: {
                            Label("一键加载代理流进行实时调色", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            status.isNativeBackendAvailable
                                ? "已检测到 .CRM 底层解码后端"
                                : "当前无 iOS 原生 .CRM 像素解码后端",
                            systemImage: "info.circle"
                        )
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.orange)

                        Text("已完成 ISOBMFF / Canon UUID 容器元数据解析。因 iOS 系统尚未开放 Cinema RAW Light 硬件解码接口且当前未链接第三方 .CRM SDK，可手动关联相机同步录制的代理 MP4（如 _P.MP4 / S03.MP4）进行调色。")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))

                        Button {
                            onPickCompanionProxy()
                        } label: {
                            Label("手动选择伴随代理 MP4", systemImage: "folder.badge.plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(18)
        }
    }

    private func specCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}
