import SwiftUI
import UIKit
import VeyoMobileCore

struct CanonMonitorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var viewModel: DarkroomViewModel
    @State private var controller = CanonMonitorController()

    @State private var isShowingConnectionSheet = false
    @State private var isShowingStorageSheet = false
    @State private var isLUTDrawerOpen = false
    @State private var activeControlKey: String? = nil
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topStatusBar
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                monitorViewport
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                bottomMonitorDock
            }

            if let toast = controller.statusToast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.5), lineWidth: 0.8))
                        .padding(.bottom, 180)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            OrientationManager.shared.setAllowLandscape(true)
            controller.startAutoConnectIfPossible()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                controller.handleAppBecameActive()
            }
        }
        .onDisappear {
            controller.disconnect()
            OrientationManager.shared.setAllowLandscape(false)
        }
        .sheet(isPresented: $isShowingConnectionSheet) {
            CanonConnectionSheet(controller: controller)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingStorageSheet) {
            CanonMediaBrowserSheet(controller: controller, viewModel: viewModel)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Top Status Bar

    private var topStatusBar: some View {
        HStack(spacing: 8) {
            Button {
                controller.disconnect()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)

            // Connection Status Pill
            Button {
                isShowingConnectionSheet = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)

                    Text(statusTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if controller.connectionState.isConnected && controller.telemetry.liveFPS > 0.5 {
                        Text("\(Int(controller.telemetry.liveFPS.rounded()))fps")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.accent)
                    }

                    if let dev = controller.connectionState.connectedDevice, !dev.batteryLevel.isEmpty {
                        Text("· \(dev.batteryLevel)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule().stroke(statusDotColor.opacity(0.45), lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if controller.connectionState.isConnected {
                Button {
                    controller.refreshStorageContents()
                    isShowingStorageSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sdcard.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("卡槽")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                isShowingConnectionSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "wifi.router")
                        .font(.system(size: 11, weight: .semibold))
                    Text("连接")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(VeyoTheme.onAccent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var statusDotColor: Color {
        switch controller.connectionState {
        case .disconnected: Color.gray
        case .connecting: Color.orange
        case .connected: controller.telemetry.isRecording ? Color.red : Color.green
        case .error: Color.red
        }
    }

    private var statusTitle: String {
        switch controller.connectionState {
        case .disconnected: "未连接相机"
        case .connecting: "连接中…"
        case .connected(let info): info.productName
        case .error: "连接失败"
        }
    }

    // MARK: - Main Monitor Canvas

    private var monitorViewport: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Color(white: 0.05)

                if let image = controller.liveFrameImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(zoomScale)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    zoomScale = min(max(1.0, lastZoomScale * value), 4.0)
                                }
                                .onEnded { _ in
                                    lastZoomScale = zoomScale
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                zoomScale = zoomScale > 1.05 ? 1.0 : 2.0
                                lastZoomScale = zoomScale
                            }
                        }

                    // Frame Guide Overlay
                    if let targetAspect = controller.overlayConfig.frameGuide.aspectWidthOverHeight {
                        monitorFrameGuideMask(in: size, targetAspect: targetAspect)
                            .allowsHitTesting(false)
                    }

                    // Rule-of-Thirds Grid
                    if controller.overlayConfig.showGrid {
                        monitorGridOverlay
                            .allowsHitTesting(false)
                    }

                    // Top-Left Active LUT / Zoom Badge
                    VStack {
                        HStack(alignment: .top) {
                            HStack(spacing: 6) {
                                if controller.telemetry.isRecording {
                                    HStack(spacing: 4) {
                                        Circle().fill(Color.red).frame(width: 7, height: 7)
                                        Text("REC")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.white)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.red.opacity(0.82), in: Capsule())
                                }

                                if controller.overlayConfig.lutSelection.isActive {
                                    Text(controller.overlayConfig.isHoldingOriginal
                                         ? "原片对比 (Log)"
                                         : "LUT · \(controller.overlayConfig.lutSelection.displayName)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.black.opacity(0.58), in: Capsule())
                                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.7), lineWidth: 0.7))
                                }

                                if zoomScale > 1.05 {
                                    Text(String(format: "%.1fx 对焦放大", zoomScale))
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(VeyoTheme.ratingStar)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.black.opacity(0.58), in: Capsule())
                                }
                            }

                            Spacer()

                            if controller.overlayConfig.showHistogram && !controller.rgbHistogram.isEmpty {
                                MonitorHistogramWidget(histogram: controller.rgbHistogram)
                            }
                        }
                        .padding(10)
                        Spacer()
                    }
                    .allowsHitTesting(false)

                    if controller.telemetry.isRecording {
                        Rectangle()
                            .stroke(Color.red.opacity(0.8), lineWidth: 2.5)
                            .allowsHitTesting(false)
                    }
                } else if controller.transportMode == .bluetooth, let dev = controller.connectionState.connectedDevice {
                    bluetoothRemoteConsole(device: dev)
                } else {
                    standbyNoSignalView
                }
            }
        }
    }

    private func bluetoothRemoteConsole(device: CameraDeviceInfo) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(VeyoTheme.accent.opacity(0.16))
                            .frame(width: 72, height: 72)
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(VeyoTheme.accent)
                    }
                    Text(device.productName)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    Text(controller.bluetoothClient.activeProtocol == .cameraConnect
                         ? "已连接 Camera Connect 蓝牙 · 可唤醒热点并切 PTP/IP"
                         : "蓝牙遥控已连接 · BR-E1 低功耗协议")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VeyoTheme.accent)
                }
                .padding(.top, 12)

                // Camera Connect Wi-Fi AP Handover Card (Free Personal Team friendly)
                if controller.bluetoothClient.activeProtocol == .cameraConnect || controller.bluetoothClient.hasWiFiCredentials || controller.bluetoothClient.wifiAPStarted {
                    cameraConnectWiFiHandoverCard
                        .padding(.horizontal, 20)
                }

                // Primary Shutter & Video REC Controls
                HStack(spacing: 16) {
                    Button {
                        controller.triggerShutter()
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "camera.circle.fill")
                                .font(.system(size: 46))
                                .foregroundStyle(.white)
                            Text("立即快门")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                        .background(VeyoTheme.accent.opacity(0.24), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(VeyoTheme.accent.opacity(0.75), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)

                    Button {
                        controller.toggleRecord()
                    } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.85), lineWidth: 2.5)
                                    .frame(width: 46, height: 46)
                                if controller.telemetry.isRecording {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.red)
                                        .frame(width: 20, height: 20)
                                } else {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 32, height: 32)
                                }
                            }
                            Text(controller.telemetry.isRecording ? "停止录像" : "开始录像")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                        .background(Color.red.opacity(controller.telemetry.isRecording ? 0.34 : 0.16), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.red.opacity(0.7), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)

                // Secondary Controls: 2s Timer, AF, Zoom W/T
                HStack(spacing: 10) {
                    bleSecondaryButton(icon: "timer", label: "2秒延时") {
                        controller.triggerBluetooth2sShutter()
                    }
                    bleSecondaryButton(icon: "viewfinder", label: "AF 对焦") {
                        controller.triggerBluetoothAF()
                    }
                    bleSecondaryButton(icon: "minus.magnifyingglass", label: "变焦 W") {
                        controller.triggerBluetoothZoom(tele: false)
                    }
                    bleSecondaryButton(icon: "plus.magnifyingglass", label: "变焦 T") {
                        controller.triggerBluetoothZoom(tele: true)
                    }
                }
                .padding(.horizontal, 20)

                VStack(alignment: .leading, spacing: 6) {
                    Label("机身必看设置", systemImage: "info.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("• 拍照模式：请将机身「驱动模式」切换为【自拍：10秒/遥控】或【自拍：2秒/遥控】。")
                    Text("• 录像模式：请在机身短片菜单中将【遥控】设为【启用】。")
                    Text("• 蓝牙仅用于低功耗遥控；需要实时取景画面时可点右上角「连接」切回 Wi-Fi CCAPI。")
                }
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 16)
        }
    }

    private var cameraConnectWiFiHandoverCard: some View {
        let ble = controller.bluetoothClient
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Wi-Fi 热点一键交接（PTP/IP 取景）", systemImage: "wifi.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.accent)
                Spacer()
                if ble.wifiAPStarted {
                    Text("热点已唤醒")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.green, in: Capsule())
                }
            }

            if ble.hasWiFiCredentials {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Wi-Fi 名称")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text(ble.wifiSSID)
                            .font(.caption.weight(.semibold).monospaced())
                            .foregroundStyle(.white)
                            .textSelection(.enabled)
                    }
                    HStack {
                        Text("8 位密码")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.6))
                        Spacer()
                        Text(ble.wifiPassword.isEmpty ? "读取中…" : ble.wifiPassword)
                            .font(.caption.weight(.bold).monospaced())
                            .foregroundStyle(VeyoTheme.accent)
                            .textSelection(.enabled)
                        if !ble.wifiPassword.isEmpty {
                            Button {
                                controller.copyCameraWiFiPassword()
                            } label: {
                                Text(ble.hasPasswordCopied ? "已复制" : "复制")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(VeyoTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text("正在等待机身返回 Wi-Fi 名称与密码；若未自动出现，请点下方按钮刷新或先在相机屏幕按 OK。")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
            }

            HStack(spacing: 8) {
                Button {
                    if ble.hasWiFiCredentials {
                        controller.wakeUpCameraWiFiAndCopyPassword()
                    } else {
                        ble.requestWiFiCredentialsRefresh()
                    }
                } label: {
                    Label(
                        ble.hasWiFiCredentials ? (ble.isStartingWiFiAP ? "正在唤醒…" : "唤醒热点并复制密码") : "读取 Wi-Fi 密码",
                        systemImage: ble.hasWiFiCredentials ? "bolt.horizontal.circle.fill" : "arrow.clockwise"
                    )
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    controller.markOpeningWiFiSettings()
                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(settingsURL)
                    }
                } label: {
                    Label("本地网络权限", systemImage: "gearshape")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Text("提示：iOS 26 已禁用 App 直跳系统 Wi-Fi。请从右上角下拉「控制中心」→ 长按 Wi-Fi → 选相机热点并粘贴密码，再点下方建连。")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.62))

            Button {
                controller.connectPTPIPAfterWiFiJoin()
            } label: {
                Label("已连上相机热点 → 建立 PTP/IP 取景", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VeyoTheme.accent.opacity(0.5), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.accent.opacity(0.45), lineWidth: 1))
    }

    private func bleSecondaryButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private var standbyNoSignalView: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(VeyoTheme.accent.opacity(0.12))
                        .frame(width: 68, height: 68)
                    Image(systemName: controller.connectionState.isConnecting ? "antenna.radiowaves.left.and.right" : "video.badge.waveform")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(VeyoTheme.accent)
                }
                .padding(.top, 18)

                VStack(spacing: 6) {
                    Text(standbyHeadline)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text(standbySubtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                if controller.connectionState.isConnecting {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(VeyoTheme.accent)
                        if controller.transportMode != .ptpip {
                            Button {
                                controller.connectPTPIPAfterWiFiJoin(host: "192.168.1.2", port: 15740)
                            } label: {
                                Label("已连相机 Wi-Fi (EOS Utility) → 立即 PTP/IP 取景", systemImage: "wifi")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(VeyoTheme.onAccent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(VeyoTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if controller.bluetoothClient.connectedDeviceID != nil {
                            Button {
                                controller.bluetoothClient.requestWiFiCredentialsRefresh()
                            } label: {
                                Text("相机已配对？跳过等待直接读取 Wi-Fi")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                isShowingConnectionSheet = true
                            } label: {
                                Label("蓝牙 / Wi-Fi 连接相机", systemImage: "dot.radiowaves.left.and.right")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.onAccent)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .background(VeyoTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                controller.applyPreset(CameraMonitorPresetProfile.defaults.last!)
                                controller.connect()
                            } label: {
                                Label("模拟 C-Log3 信号", systemImage: "wand.and.rays")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(Color.white.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            controller.connectPTPIPAfterWiFiJoin(host: "192.168.1.2", port: 15740)
                        } label: {
                            Label("已连 EOS Utility Wi-Fi → 立即 PTP/IP 取景", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.10), in: Capsule())
                                .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.55), lineWidth: 0.9))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Keep Wi-Fi handover card visible even if PTP/IP timed out before joining camera Wi-Fi
                if controller.bluetoothClient.hasWiFiCredentials || controller.bluetoothClient.wifiAPStarted {
                    cameraConnectWiFiHandoverCard
                }

                if !controller.bluetoothClient.debugLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("蓝牙握手诊断日志（最新在上）")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(VeyoTheme.accent)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(controller.bluetoothClient.debugLogs.suffix(12).reversed().enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.75))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 130)
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 0.7))
                    .padding(.top, 4)
                }
            }
            .padding(20)
        }
    }

    private var standbyHeadline: String {
        switch controller.connectionState {
        case .disconnected: "佳能外接相机 · 等待连接"
        case .connecting(let msg): msg
        case .connected: "正在等待实时画面帧…"
        case .error: "无法连接到相机"
        }
    }

    private var standbySubtitle: String {
        switch controller.connectionState {
        case .error(let msg):
            msg
        default:
            "支持「蓝牙极速遥控 (BR-E1)」免配网直连快门/对焦/录像，也支持 Wi-Fi CCAPI 实时监看与 LUT 还原。"
        }
    }

    private var monitorGridOverlay: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            Path { p in
                p.move(to: CGPoint(x: w / 3, y: 0))
                p.addLine(to: CGPoint(x: w / 3, y: h))
                p.move(to: CGPoint(x: w * 2 / 3, y: 0))
                p.addLine(to: CGPoint(x: w * 2 / 3, y: h))
                p.move(to: CGPoint(x: 0, y: h / 3))
                p.addLine(to: CGPoint(x: w, y: h / 3))
                p.move(to: CGPoint(x: 0, y: h * 2 / 3))
                p.addLine(to: CGPoint(x: w, y: h * 2 / 3))
            }
            .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
        }
    }

    private func monitorFrameGuideMask(in size: CGSize, targetAspect: CGFloat) -> some View {
        let currentAspect = size.width / max(1, size.height)
        return ZStack {
            if targetAspect > currentAspect {
                let activeH = size.width / targetAspect
                let barH = max(0, (size.height - activeH) * 0.5)
                VStack(spacing: 0) {
                    Color.black.opacity(0.55).frame(height: barH)
                    Rectangle().fill(Color.white.opacity(0.45)).frame(height: 0.75)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.45)).frame(height: 0.75)
                    Color.black.opacity(0.55).frame(height: barH)
                }
            } else {
                let activeW = size.height * targetAspect
                let barW = max(0, (size.width - activeW) * 0.5)
                HStack(spacing: 0) {
                    Color.black.opacity(0.55).frame(width: barW)
                    Rectangle().fill(Color.white.opacity(0.45)).frame(width: 0.75)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.45)).frame(width: 0.75)
                    Color.black.opacity(0.55).frame(width: barW)
                }
            }
        }
    }

    // MARK: - Bottom Monitor Dock

    private var bottomMonitorDock: some View {
        VStack(spacing: 8) {
            if isLUTDrawerOpen {
                lutSelectorStrip
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let key = activeControlKey {
                parameterValueStrip(for: key)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Row 1: Monitor Tools
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    monitorToolChip(
                        icon: "cube.transparent",
                        label: controller.overlayConfig.lutSelection.isActive ? controller.overlayConfig.lutSelection.displayName : "LUT",
                        isActive: isLUTDrawerOpen || controller.overlayConfig.lutSelection.isActive
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isLUTDrawerOpen.toggle()
                            if isLUTDrawerOpen { activeControlKey = nil }
                        }
                    }

                    monitorToolChip(
                        icon: "viewfinder.circle",
                        label: "峰值",
                        isActive: controller.overlayConfig.showFocusPeaking
                    ) {
                        controller.overlayConfig.showFocusPeaking.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }

                    monitorToolChip(
                        icon: "lines.measurement.horizontal",
                        label: "斑马纹",
                        isActive: controller.overlayConfig.showZebra
                    ) {
                        controller.overlayConfig.showZebra.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }

                    monitorToolChip(
                        icon: "chart.bar.xaxis",
                        label: "直方图",
                        isActive: controller.overlayConfig.showHistogram
                    ) {
                        controller.overlayConfig.showHistogram.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }

                    monitorToolChip(
                        icon: "aspectratio",
                        label: controller.overlayConfig.frameGuide.label,
                        isActive: controller.overlayConfig.frameGuide != .off
                    ) {
                        let all = MonitorFrameGuide.allCases
                        if let idx = all.firstIndex(of: controller.overlayConfig.frameGuide) {
                            controller.overlayConfig.frameGuide = all[(idx + 1) % all.count]
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }

                    monitorToolChip(
                        icon: "grid",
                        label: "网格",
                        isActive: controller.overlayConfig.showGrid
                    ) {
                        controller.overlayConfig.showGrid.toggle()
                    }

                    if controller.overlayConfig.lutSelection.isActive {
                        HStack(spacing: 4) {
                            Image(systemName: controller.overlayConfig.isHoldingOriginal ? "eye.slash.fill" : "eye.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(controller.overlayConfig.isHoldingOriginal ? "原片" : "按住对比")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(controller.overlayConfig.isHoldingOriginal ? VeyoTheme.onAccent : .white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            controller.overlayConfig.isHoldingOriginal ? VeyoTheme.ratingStar : Color.white.opacity(0.12),
                            in: Capsule()
                        )
                        .onLongPressGesture(minimumDuration: 0.05, pressing: { pressing in
                            controller.overlayConfig.isHoldingOriginal = pressing
                        }, perform: {})
                    }
                }
                .padding(.horizontal, 14)
            }

            // Row 2: Camera Telemetry + Remote Shutter & REC
            HStack(spacing: 8) {
                telemetryPill(key: "av", title: "光圈", value: controller.telemetry.aperture)
                telemetryPill(key: "tv", title: "快门", value: controller.telemetry.shutterSpeed)
                telemetryPill(key: "iso", title: "ISO", value: controller.telemetry.iso)
                telemetryPill(key: "wb", title: "WB", value: controller.telemetry.whiteBalance)

                Spacer(minLength: 4)

                // Photo Shutter
                Button {
                    controller.triggerShutter()
                } label: {
                    Image(systemName: "camera.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(controller.connectionState.isConnected ? .white : .white.opacity(0.3))
                }
                .buttonStyle(.plain)
                .disabled(!controller.connectionState.isConnected || controller.isTriggeringAction)

                // Video REC
                Button {
                    controller.toggleRecord()
                } label: {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.75), lineWidth: 2)
                            .frame(width: 34, height: 34)
                        if controller.telemetry.isRecording {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.red)
                                .frame(width: 14, height: 14)
                        } else {
                            Circle()
                                .fill(controller.connectionState.isConnected ? Color.red : Color.red.opacity(0.35))
                                .frame(width: 24, height: 24)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!controller.connectionState.isConnected)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .background(Color(white: 0.08).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.75)
        }
    }

    private func monitorToolChip(
        icon: String,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? VeyoTheme.onAccent : .white.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? VeyoTheme.accent : Color.white.opacity(0.11), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func telemetryPill(key: String, title: String, value: String) -> some View {
        let isSelected = activeControlKey == key
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                activeControlKey = (activeControlKey == key) ? nil : key
                if activeControlKey != nil { isLUTDrawerOpen = false }
            }
        } label: {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(isSelected ? VeyoTheme.onAccent.opacity(0.85) : .white.opacity(0.55))
                Text(value)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(isSelected ? VeyoTheme.onAccent : .white)
                    .lineLimit(1)
            }
            .frame(minWidth: 50)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                isSelected ? VeyoTheme.accent : Color.white.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private var lutSelectorStrip: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    lutOptionButton(selection: .none)
                    lutOptionButton(selection: .builtInCLog3ToRec709)
                    ForEach(viewModel.importedVideoLUTs) { lut in
                        lutOptionButton(selection: .importedCube(id: lut.id, name: lut.name))
                    }
                }
                .padding(.horizontal, 14)
            }

            if controller.overlayConfig.lutSelection.isActive {
                HStack(spacing: 10) {
                    Text("LUT 强度 \(Int((controller.overlayConfig.lutIntensity * 100).rounded()))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 88, alignment: .leading)
                    Slider(value: $controller.overlayConfig.lutIntensity, in: 0...1)
                        .tint(VeyoTheme.accent)
                }
                .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05))
    }

    private func lutOptionButton(selection: MonitorLUTSelection) -> some View {
        let isSelected = controller.overlayConfig.lutSelection == selection
        return Button {
            controller.overlayConfig.lutSelection = selection
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Text(selection.displayName)
                .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? VeyoTheme.onAccent : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? VeyoTheme.accent : Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func parameterValueStrip(for key: String) -> some View {
        let values: [String] = {
            switch key {
            case "av": return controller.telemetry.availableApertures.isEmpty ? ["f/1.4", "f/2.0", "f/2.8", "f/4.0", "f/5.6", "f/8.0"] : controller.telemetry.availableApertures
            case "tv": return controller.telemetry.availableShutters.isEmpty ? ["1/50", "1/100", "1/125", "1/250", "1/500", "1/1000"] : controller.telemetry.availableShutters
            case "iso": return controller.telemetry.availableISOs.isEmpty ? ["AUTO", "100", "200", "400", "800", "1600", "3200"] : controller.telemetry.availableISOs
            case "wb": return controller.telemetry.availableWBs.isEmpty ? ["AWB", "3200K", "4500K", "5600K", "6500K"] : controller.telemetry.availableWBs
            default: return []
            }
        }()
        let currentVal: String = {
            switch key {
            case "av": controller.telemetry.aperture
            case "tv": controller.telemetry.shutterSpeed
            case "iso": controller.telemetry.iso
            case "wb": controller.telemetry.whiteBalance
            default: ""
            }
        }()

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(values, id: \.self) { val in
                    let isCurrent = val.caseInsensitiveCompare(currentVal) == .orderedSame
                    Button {
                        controller.updateParameter(key: key, value: val)
                    } label: {
                        Text(val)
                            .font(.system(size: 11, weight: isCurrent ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(isCurrent ? VeyoTheme.onAccent : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isCurrent ? VeyoTheme.accent : Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05))
    }
}

// MARK: - Live RGB Histogram Overlay Widget

private struct MonitorHistogramWidget: View {
    let histogram: MonitorRGBHistogram

    var body: some View {
        Canvas { ctx, size in
            drawChannel(histogram.red, color: Color.red.opacity(0.55), in: ctx, size: size)
            drawChannel(histogram.green, color: Color.green.opacity(0.55), in: ctx, size: size)
            drawChannel(histogram.blue, color: Color.blue.opacity(0.55), in: ctx, size: size)
        }
        .frame(width: 112, height: 48)
        .padding(5)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.7)
        )
    }

    private func drawChannel(_ bins: [Float], color: Color, in ctx: GraphicsContext, size: CGSize) {
        guard bins.count > 1 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        let stepX = size.width / CGFloat(bins.count - 1)
        for (i, val) in bins.enumerated() {
            let x = CGFloat(i) * stepX
            let y = size.height * (1.0 - CGFloat(min(max(val, 0), 1)))
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        ctx.fill(path, with: .color(color))
    }
}

// MARK: - Canon Connection Setup Sheet

private struct CanonConnectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var controller: CanonMonitorController
    @State private var portText: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("连接方式") {
                    Picker("通信协议", selection: $controller.transportMode) {
                        ForEach(CameraMonitorTransportMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .onChange(of: controller.transportMode) { _, newMode in
                        if newMode == .bluetooth {
                            controller.startBluetoothScan()
                        } else {
                            controller.stopBluetoothScan()
                            if newMode.defaultPort > 0 {
                                controller.portNumber = newMode.defaultPort
                                portText = "\(newMode.defaultPort)"
                            }
                        }
                    }

                    Text(controller.transportMode.subtitle)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textMuted)
                }

                if controller.transportMode == .bluetooth {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(controller.bluetoothClient.isScanning ? "正在扫描附近蓝牙设备…" : "蓝牙扫描")
                                    .font(.subheadline.weight(.semibold))
                                Text(controller.bluetoothClient.lastStatusMessage)
                                    .font(.caption2)
                                    .foregroundStyle(VeyoTheme.textSecondary)
                            }
                            Spacer()
                            if controller.bluetoothClient.isScanning {
                                ProgressView()
                                    .tint(VeyoTheme.accent)
                                    .padding(.trailing, 4)
                                Button("停止") {
                                    controller.stopBluetoothScan()
                                }
                                .font(.caption.weight(.semibold))
                            } else {
                                Button("扫描") {
                                    controller.startBluetoothScan()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.accent)
                            }
                        }

                        Toggle("显示全部附近蓝牙设备（若修改过相机昵称）", isOn: Binding(
                            get: { controller.bluetoothClient.showAllNamedDevices },
                            set: { newVal in
                                controller.bluetoothClient.showAllNamedDevices = newVal
                                controller.startBluetoothScan()
                            }
                        ))
                        .font(.caption)

                        if controller.bluetoothClient.discoveredDevices.isEmpty {
                            Text("暂未发现佳能相机。请先在相机打开「Wi-Fi/蓝牙连接 → 连接无线遥控器 → 添加要连接的设备」，保持在配对界面。")
                                .font(.caption)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        } else {
                            ForEach(controller.bluetoothClient.discoveredDevices) { device in
                                Button {
                                    controller.connectBluetoothDevice(device)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: device.advertisesCanonService ? "camera.fill" : "dot.radiowaves.left.and.right")
                                            .foregroundStyle(VeyoTheme.accent)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(device.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(VeyoTheme.textPrimary)
                                                if device.protocolKind != .unknown {
                                                    Text(device.protocolKind.badgeText)
                                                        .font(.system(size: 9, weight: .bold))
                                                        .foregroundStyle(VeyoTheme.accent)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 2)
                                                        .background(VeyoTheme.accent.opacity(0.15), in: Capsule())
                                                }
                                            }
                                            Text(device.advertisesCanonService ? "已识别佳能服务 · 信号 \(device.rssi) dBm" : "附近蓝牙设备 · 信号 \(device.rssi) dBm")
                                                .font(.caption2)
                                                .foregroundStyle(VeyoTheme.textSecondary)
                                        }
                                        Spacer()
                                        Text("连接")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(VeyoTheme.onAccent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(VeyoTheme.accent, in: Capsule())
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("附近佳能蓝牙相机（支持 Camera Connect / BR-E1）")
                    }

                    if controller.bluetoothClient.hasWiFiCredentials || controller.bluetoothClient.wifiAPStarted {
                        Section("已读取的相机 Wi-Fi 热点（免费个人账号交接）") {
                            if !controller.bluetoothClient.wifiSSID.isEmpty {
                                HStack {
                                    Text("SSID")
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                    Spacer()
                                    Text(controller.bluetoothClient.wifiSSID)
                                        .font(.footnote.weight(.semibold).monospaced())
                                        .textSelection(.enabled)
                                }
                            }
                            if !controller.bluetoothClient.wifiPassword.isEmpty {
                                HStack {
                                    Text("密码")
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                    Spacer()
                                    Text(controller.bluetoothClient.wifiPassword)
                                        .font(.footnote.weight(.bold).monospaced())
                                        .foregroundStyle(VeyoTheme.accent)
                                        .textSelection(.enabled)
                                    Button("复制") {
                                        controller.copyCameraWiFiPassword()
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                            Button("唤醒相机 Wi-Fi 并复制密码") {
                                controller.wakeUpCameraWiFiAndCopyPassword()
                            }
                            .foregroundStyle(VeyoTheme.accent)
                            Button("已连上热点 → 建立 PTP/IP 取景") {
                                controller.connectPTPIPAfterWiFiJoin()
                                dismiss()
                            }
                        }
                    }

                    Section("配对步骤（推荐 Camera Connect 模式）") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("方式 A（推荐 · 可唤醒热点 + 实时取景）：")
                                .fontWeight(.semibold)
                            Text("1. 打开相机「连接至智能手机」→ 按 SET 下页进入「连接到 Camera Connect（显示 EOSR6V_WEI）」。")
                            Text("2. 在上方列表点相机名；首次握手若机身弹出确认框，按 OK 即可自动记住设备。")
                            Text("3. 连接后自动读取 Wi-Fi 名称和 8 位密码，点「唤醒热点并复制密码」→ 去系统 Wi-Fi 粘贴连上 → 点「建立 PTP/IP 取景」。")
                            Text("方式 B（纯蓝牙快门/录像）：相机进入「连接无线遥控器（BR-E1）」，配对后即可免 Wi-Fi 遥控。")
                                .padding(.top, 4)
                        }
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                    }
                } else {
                    Section("快速预设") {
                        ForEach(CameraMonitorPresetProfile.defaults) { preset in
                            Button {
                                controller.applyPreset(preset)
                                portText = preset.port > 0 ? "\(preset.port)" : ""
                                if preset.mode == .bluetooth {
                                    controller.startBluetoothScan()
                                } else {
                                    controller.connect()
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: preset.mode.systemImage)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.accent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(VeyoTheme.textPrimary)
                                        Text(preset.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(VeyoTheme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "bolt.fill")
                                        .font(.caption)
                                        .foregroundStyle(VeyoTheme.accent)
                                }
                            }
                        }
                    }

                    if controller.transportMode == .ccapi || controller.transportMode == .ptpip {
                        Section("网络参数") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(controller.transportMode == .ccapi ? "相机 URL 或 IP 地址" : "相机 IP 地址")
                                    .font(.caption)
                                    .foregroundStyle(VeyoTheme.textSecondary)
                                TextField("192.168.1.2 或粘贴屏幕完整地址", text: $controller.hostAddress)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.footnote.monospaced())
                            }

                            HStack {
                                Text("端口")
                                    .foregroundStyle(VeyoTheme.textSecondary)
                                Spacer()
                                TextField("\(controller.transportMode.defaultPort)", text: $portText)
                                    .multilineTextAlignment(.trailing)
                                    .keyboardType(.numberPad)
                                    .font(.body.monospaced())
                                    .onChange(of: portText) { _, newVal in
                                        if let p = Int(newVal), p > 0 {
                                            controller.portNumber = p
                                        }
                                    }
                            }

                            if controller.transportMode == .ccapi {
                                Toggle("优先 HTTPS 安全连接 (443)", isOn: $controller.preferHTTPS)
                                    .onChange(of: controller.preferHTTPS) { _, isOn in
                                        if isOn && controller.portNumber == 8080 {
                                            controller.portNumber = 443
                                            portText = "443"
                                        } else if !isOn && controller.portNumber == 443 {
                                            controller.portNumber = 8080
                                            portText = "8080"
                                        }
                                    }

                                HStack {
                                    Text("用户名（可选）")
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                    Spacer()
                                    TextField("未开启认证可留空", text: $controller.authUsername)
                                        .multilineTextAlignment(.trailing)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.footnote.monospaced())
                                }

                                HStack {
                                    Text("密码（可选）")
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                    Spacer()
                                    SecureField("未开启认证可留空", text: $controller.authPassword)
                                        .multilineTextAlignment(.trailing)
                                        .font(.footnote.monospaced())
                                }
                            }
                        }
                    }
                }

                Section {
                    if controller.transportMode != .bluetooth {
                        Button {
                            controller.connect()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text("立即连接")
                                    .font(.headline)
                                    .foregroundStyle(VeyoTheme.onAccent)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                        .listRowBackground(VeyoTheme.accent)
                    }

                    if controller.connectionState.isConnected {
                        Button(role: .destructive) {
                            controller.disconnect()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text("断开当前连接")
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("外接相机连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                portText = controller.portNumber > 0 ? "\(controller.portNumber)" : ""
                if controller.transportMode == .bluetooth {
                    controller.startBluetoothScan()
                }
            }
            .onDisappear {
                controller.stopBluetoothScan()
            }
        }
    }
}

// MARK: - In-Camera SD Card Media Browser Sheet

private struct CanonMediaBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var controller: CanonMonitorController
    @Bindable var viewModel: DarkroomViewModel

    var body: some View {
        NavigationStack {
            Group {
                if controller.isLoadingStorage {
                    VStack(spacing: 12) {
                        ProgressView().tint(VeyoTheme.accent)
                        Text("正在读取相机 SD 卡目录…")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if controller.storageItems.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "sdcard")
                            .font(.system(size: 32))
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text("未读取到机内素材")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Text("请确认相机已通过 CCAPI 连接且已插入存储卡（路线 C 后续将支持 Type-C 有线高速导图）。")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(controller.storageItems) { item in
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(VeyoTheme.controlSurface)
                                if let thumb = controller.storageThumbnails[item.id] {
                                    Image(uiImage: thumb)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Image(systemName: item.assetType == .video ? "film" : "photo")
                                        .foregroundStyle(VeyoTheme.textMuted)
                                }
                            }
                            .frame(width: 64, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.filename)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(item.formatBadge)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(item.isRAW ? VeyoTheme.ratingStar : VeyoTheme.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(VeyoTheme.controlSurface, in: Capsule())
                                    Text(item.directory)
                                        .font(.caption2)
                                        .foregroundStyle(VeyoTheme.textMuted)
                                }
                            }

                            Spacer()

                            if controller.downloadingItemID == item.id {
                                ProgressView()
                                    .tint(VeyoTheme.accent)
                            } else {
                                Button("导入") {
                                    Task {
                                        _ = await controller.downloadAndImport(item: item, into: viewModel)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.onAccent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(VeyoTheme.accent, in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle("机内卡槽素材")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        controller.refreshStorageContents()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }
}
