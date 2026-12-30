import SwiftUI
import VeyoMobileCore

/// Apple AirPods-style floating bottom proximity connection sheet for previously paired DJI Osmo Action 5 Pro cameras.
struct DJIProximityPopupCardView: View {
    @Bindable var ble: DJIBluetoothService
    let device: DJIDiscoveredPeripheral
    let onOpenHub: () -> Void
    let onDismiss: () -> Void

    @State private var pulseRing = false

    var body: some View {
        VStack(spacing: 18) {
            // Top bar: Device name + circular dismiss button (AirPods card header)
            ZStack {
                VStack(spacing: 2) {
                    Text(device.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundStyle(ble.isPaired ? VeyoTheme.accent : VeyoTheme.textSecondary)
                }
                .padding(.horizontal, 36)

                HStack {
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Center Hero: Action 5 Pro stylized silhouette with subtle pulsing radar ring
            ZStack {
                Circle()
                    .stroke(VeyoTheme.accent.opacity(pulseRing ? 0.0 : 0.35), lineWidth: 2)
                    .frame(width: pulseRing ? 148 : 96, height: pulseRing ? 148 : 96)
                    .animation(
                        .easeOut(duration: 1.8).repeatForever(autoreverses: false),
                        value: pulseRing
                    )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [VeyoTheme.accent.opacity(0.22), Color.clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 68
                        )
                    )
                    .frame(width: 132, height: 132)

                action5ProBodyGlyph
            }
            .frame(height: 124)

            // Live telemetry strip once connected (like AirPods battery readout)
            if ble.isPaired {
                HStack(spacing: 16) {
                    metricChip(
                        icon: "battery.75percent",
                        label: "电量",
                        value: ble.telemetry.batteryPercent.map { "\($0)%" } ?? "同步中"
                    )
                    metricChip(
                        icon: "internaldrive",
                        label: "剩余空间",
                        value: ble.telemetry.freeStorageMB > 0 ? ble.telemetry.formattedFreeStorage : "同步中"
                    )
                    metricChip(
                        icon: ble.telemetry.mode.systemImage,
                        label: "模式",
                        value: ble.telemetry.mode.displayName
                    )
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // Bottom CTA buttons
            VStack(spacing: 10) {
                if ble.isPaired {
                    Button(action: onOpenHub) {
                        Text("进入遥控与 Wi-Fi 导片")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button("完成", action: onDismiss)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                } else {
                    Button {
                        ble.connectFromProximityPopup()
                    } label: {
                        HStack(spacing: 8) {
                            if ble.isConnecting {
                                ProgressView()
                                    .tint(VeyoTheme.onAccent)
                                    .scaleEffect(0.85)
                            }
                            Text(connectButtonTitle)
                                .font(.subheadline.weight(.bold))
                        }
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(ble.isConnecting)

                    Button("暂不连接", action: onDismiss)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .onAppear {
            pulseRing = true
        }
    }

    private var subtitleText: String {
        switch ble.pairingState {
        case .paired:
            return "已自动连接 · R-SDK 就绪"
        case .connecting:
            return "正在免密重连…"
        case .awaitingCameraConfirmation:
            return "请在相机屏幕上点击允许"
        case .failed(let msg):
            return "连接失败：\(msg)"
        case .rejected:
            return "相机已拒绝连接"
        case .disconnected:
            return "\(device.model.displayName) · 附近已开机"
        }
    }

    private var connectButtonTitle: String {
        switch ble.pairingState {
        case .connecting:
            return "正在连接…"
        case .awaitingCameraConfirmation:
            return "等待相机确认…"
        default:
            return "连接"
        }
    }

    private var action5ProBodyGlyph: some View {
        ZStack {
            // Camera body
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.24), Color(white: 0.13)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 112, height: 74)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 10, y: 6)

            HStack(spacing: 12) {
                // Front OLED mini screen + status LED
                VStack(alignment: .leading, spacing: 6) {
                    Circle()
                        .fill(ble.isPaired ? Color.green : VeyoTheme.accent)
                        .frame(width: 6, height: 6)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(0.85))
                        .frame(width: 34, height: 32)
                        .overlay(
                            Text("5 PRO")
                                .font(.system(size: 7.5, weight: .black, design: .rounded))
                                .foregroundStyle(VeyoTheme.accent)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
                        )
                }

                // Wide-angle lens barrel
                ZStack {
                    Circle()
                        .fill(Color(white: 0.08))
                        .frame(width: 46, height: 46)
                        .overlay(
                            Circle()
                                .stroke(VeyoTheme.accent.opacity(0.85), lineWidth: 2)
                        )
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [VeyoTheme.accent.opacity(0.55), Color(white: 0.06)],
                                center: .topLeading,
                                startRadius: 2,
                                endRadius: 18
                            )
                        )
                        .frame(width: 28, height: 28)
                    Circle()
                        .fill(Color.white.opacity(0.65))
                        .frame(width: 5, height: 5)
                        .offset(x: -5, y: -5)
                }
            }
        }
    }

    private func metricChip(icon: String, label: String, value: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(VeyoTheme.accent)
            Text(value)
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(VeyoTheme.textPrimary)
                .lineLimit(1)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
