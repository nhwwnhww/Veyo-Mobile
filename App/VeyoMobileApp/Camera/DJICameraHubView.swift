import CoreBluetooth
import SwiftUI
import VeyoMobileCore

enum DJICameraHubTab: String, CaseIterable, Identifiable {
    case remote = "蓝牙遥控"
    case wifiMedia = "Wi-Fi 导片"

    var id: String { rawValue }
}

/// Unified DJI Osmo Action 5 Pro (R-SDK BLE Remote + GPS Push + Wi-Fi 6 Wireless Offload) hub.
struct DJICameraHubView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DarkroomViewModel

    private var ble: DJIBluetoothService { viewModel.djiBluetooth }
    private var wifi: DJIWiFiMediaService { viewModel.djiWiFi }
    @State private var activeTab: DJICameraHubTab = .remote
    @State private var selectedRemoteIDs: Set<String> = []
    @State private var deleteFromCameraAfterDownload = false
    @State private var isShowingLogs = false
    @State private var isPasswordVisible = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                tabSwitcher
                    .padding(.horizontal, 16)

                if activeTab == .remote {
                    bleRemoteContent
                } else {
                    wifiMediaContent
                }
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("DJI Action 5 Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        ble.stopScan()
                        dismiss()
                    }
                    .foregroundStyle(VeyoTheme.textPrimary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if ble.isPaired {
                        Button("断开") {
                            ble.disconnect()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.destructive)
                    }
                }
            }
            .onAppear {
                ble.ensureInitialized()
                ble.proximityDetectedDevice = nil
                if (wifi.ssid.isEmpty || wifi.ssid == "OsmoAction5Pro-"),
                   let name = ble.connectedDeviceName, !name.isEmpty {
                    wifi.ssid = name
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var tabSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(DJICameraHubTab.allCases) { tab in
                let selected = activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        activeTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(selected ? VeyoTheme.activePill : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(VeyoTheme.surface, in: Capsule())
        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - D1: BLE Remote & Live GPS

    private var bleRemoteContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                connectionCard
                if ble.isPaired {
                    telemetryHUDCard
                    shutterAndHighlightCard
                    modeSelectorCard
                    gpsPushCard
                } else {
                    discoveredDevicesCard
                }
                bleDiagnosticLogCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(ble.isPaired ? Color.green : VeyoTheme.warningAmber)
                    .frame(width: 9, height: 9)
                Text(ble.connectedDeviceName ?? "未连接 DJI Osmo Action")
                    .font(.headline)
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text(pairingStatusLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ble.isPaired ? Color.green : VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }

            if !ble.isPaired {
                HStack(spacing: 10) {
                    Button {
                        if ble.isScanning {
                            ble.stopScan()
                        } else {
                            ble.startScan()
                        }
                    } label: {
                        Label(ble.isScanning ? "停止扫描" : "扫描附近 Action 5 Pro", systemImage: ble.isScanning ? "stop.circle" : "antenna.radiowaves.left.and.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private var discoveredDevicesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("附近设备")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

            if ble.discoveredDevices.isEmpty {
                Text("请保持 Action 5 Pro 开机且开启「无线连接」，点击上方扫描。首次连接时请在相机屏幕上点击允许配对。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textMuted)
                    .padding(.vertical, 6)
            } else {
                ForEach(ble.discoveredDevices) { device in
                    Button {
                        ble.connect(to: device)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(device.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                    if device.isPreviouslyPaired {
                                        Text("免密重连")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(VeyoTheme.onAccent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(VeyoTheme.accent, in: Capsule())
                                    }
                                }
                                Text("\(device.model.displayName) · \(device.rssi) dBm")
                                    .font(.caption2)
                                    .foregroundStyle(VeyoTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textMuted)
                        }
                        .padding(10)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private var telemetryHUDCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                telemetryPill(
                    icon: "battery.75percent",
                    title: "电量",
                    value: ble.telemetry.batteryPercent.map { "\($0)%" } ?? "--"
                )
                telemetryPill(
                    icon: "internaldrive",
                    title: "剩余空间",
                    value: ble.telemetry.formattedFreeStorage
                )
                telemetryPill(
                    icon: "clock",
                    title: "可录时长",
                    value: ble.telemetry.formattedRemainingRecordTime
                )
            }
            HStack {
                Text(ble.telemetry.modeDetailText ?? ble.telemetry.mode.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text(ble.telemetry.status.displayName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ble.telemetry.status.isRecording ? Color.red : VeyoTheme.accent)
                if ble.telemetry.status.isRecording {
                    Text(ble.telemetry.formattedRecordTimer)
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(Color.red)
                }
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private func telemetryPill(icon: String, title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(VeyoTheme.accent)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(VeyoTheme.textPrimary)
                .lineLimit(1)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var shutterAndHighlightCard: some View {
        HStack(spacing: 12) {
            Button {
                if ble.telemetry.mode.isPhotoMode {
                    ble.triggerShutter()
                } else {
                    ble.toggleRecording()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: ble.telemetry.status.isRecording ? "stop.fill" : (ble.telemetry.mode.isPhotoMode ? "camera.aperture" : "record.circle.fill"))
                        .font(.title3)
                    Text(ble.telemetry.status.isRecording ? "停止录制" : (ble.telemetry.mode.isPhotoMode ? "拍照" : "开始录制"))
                        .font(.headline.weight(.bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(ble.telemetry.status.isRecording ? Color.red : VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                ble.markHighlight()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "star.circle.fill")
                        .font(.title3)
                        .foregroundStyle(VeyoTheme.ratingStar)
                    Text("Highlight")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    if !ble.sessionHighlightTimestamps.isEmpty {
                        Text("\(ble.sessionHighlightTimestamps.count) 处")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.ratingStar)
                    }
                }
                .frame(width: 92)
                .padding(.vertical, 11)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.ratingStar.opacity(0.45), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private var modeSelectorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("拍摄模式切换")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                ForEach(DJICameraMode.allCases) { mode in
                    let active = ble.telemetry.mode == mode
                    Button {
                        ble.switchMode(mode)
                    } label: {
                        Label(mode.displayName, systemImage: mode.systemImage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active ? VeyoTheme.onActivePill : VeyoTheme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(active ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private var gpsPushCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { ble.isGPSStreamingEnabled },
                set: { ble.setGPSStreaming(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("iPhone GPS 实时写入相机", systemImage: "location.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("1 Hz 通过 R-SDK 推送经纬度/速度/海拔，替代官方 GPS 遥控器")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }
            .tint(VeyoTheme.accent)

            if ble.isGPSStreamingEnabled {
                HStack(spacing: 12) {
                    Text(ble.lastGPSCoordinateText ?? "正在定位…")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                    if let kmh = ble.lastGPSSpeedKmh {
                        Text(String(format: "%.1f km/h", kmh))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(VeyoTheme.accent)
                    }
                    Text("已推送 \(ble.gpsPushCount) 次")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textMuted)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    private var bleDiagnosticLogCard: some View {
        DisclosureGroup("协议调试日志 (\(ble.logs.count))", isExpanded: $isShowingLogs) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(ble.logs.suffix(20).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 6)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(VeyoTheme.textSecondary)
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - D2: Wi-Fi 6 Wireless Offload

    private var wifiMediaContent: some View {
        let ssidBinding = Binding<String>(get: { wifi.ssid }, set: { wifi.ssid = $0 })
        let passwordBinding = Binding<String>(get: { wifi.password }, set: { wifi.password = $0 })
        return VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("相机 Wi-Fi SSID (如 OsmoAction5Pro-...)", text: ssidBinding)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    HStack(spacing: 4) {
                        Group {
                            if isPasswordVisible {
                                TextField("默认 12345678", text: passwordBinding)
                            } else {
                                SecureField("默认 12345678", text: passwordBinding)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            isPasswordVisible.toggle()
                        } label: {
                            Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(width: 128)
                    .padding(9)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await wifi.joinCameraWiFi() }
                    } label: {
                        Label(wifi.isJoiningWiFi ? "正在加入…" : "连接 Wi-Fi 6", systemImage: "wifi")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(wifi.isJoiningWiFi)

                    Button {
                        Task { await wifi.refreshRemoteMediaList() }
                    } label: {
                        Label("刷新列表", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(wifi.isLoadingMediaList)
                }

                Button {
                    wifi.openSystemWiFiSettings()
                } label: {
                    Label("复制密码并去系统设置连 Wi-Fi", systemImage: "gearshape.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(wifi.needsManualWiFiSettingsFallback ? VeyoTheme.onAccent : VeyoTheme.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            wifi.needsManualWiFiSettingsFallback ? VeyoTheme.accent : VeyoTheme.accent.opacity(0.14),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Text(wifi.statusMessage)
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
            .padding(14)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
            .padding(.horizontal, 16)

            if wifi.remoteItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.router")
                        .font(.largeTitle)
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text("连入 Action 5 Pro 热点（192.168.2.1）后，可免 Mimo 直接浏览并导入 10-bit D-Log M / HLG 视频与 DNG 照片。")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(wifi.remoteItems) { item in
                    let isSelected = selectedRemoteIDs.contains(item.id)
                    Button {
                        if isSelected {
                            selectedRemoteIDs.remove(item.id)
                        } else {
                            selectedRemoteIDs.insert(item.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textMuted)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.filename)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                HStack(spacing: 6) {
                                    Text(item.mediaType.badgeLabel)
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(VeyoTheme.controlSurface, in: Capsule())
                                    if let badge = item.colorProfileHint.badgeLabel {
                                        Text(badge)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(VeyoTheme.accent)
                                    }
                                    if !item.highlightTimestamps.isEmpty {
                                        Text("★ \(item.highlightTimestamps.count) 高光")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(VeyoTheme.ratingStar)
                                    }
                                }
                            }
                            Spacer()
                            if let dur = item.formattedDuration {
                                Text(dur)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(VeyoTheme.textSecondary)
                            }
                        }
                    }
                    .listRowBackground(VeyoTheme.surface)
                }
                .listStyle(.plain)

                VStack(spacing: 8) {
                    Toggle("下载后删除机内原片", isOn: $deleteFromCameraAfterDownload)
                        .font(.caption)
                        .tint(VeyoTheme.destructive)
                    Button {
                        let chosen = wifi.remoteItems.filter { selectedRemoteIDs.contains($0.id) }
                        wifi.downloadItems(chosen, deleteFromCameraAfterDownload: deleteFromCameraAfterDownload) { urls, highlights, failed in
                            Task {
                                await viewModel.importDJIDownloadedMedia(
                                    fileURLs: urls,
                                    highlightsByFilename: highlights,
                                    sessionHighlightsFallback: ble.sessionHighlightTimestamps,
                                    failedCount: failed
                                )
                                dismiss()
                            }
                        }
                    } label: {
                        Text(wifi.isDownloading
                             ? "正在下载 \(wifi.downloadCurrentIndex)/\(wifi.downloadTotalCount)：\(wifi.downloadCurrentFilename)"
                             : "导入所选 \(selectedRemoteIDs.count) 个素材到微影")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(selectedRemoteIDs.isEmpty ? VeyoTheme.accent.opacity(0.3) : VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedRemoteIDs.isEmpty || wifi.isDownloading)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }

    private var pairingStatusLabel: String {
        switch ble.pairingState {
        case .disconnected: "未连接"
        case .connecting: "连接中…"
        case .awaitingCameraConfirmation: "请在相机屏幕点允许"
        case .paired: "已连接 R-SDK"
        case .rejected: "配对被拒绝"
        case .failed(let msg): "失败：\(msg)"
        }
    }
}
