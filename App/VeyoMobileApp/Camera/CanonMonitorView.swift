import AVFoundation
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
    @State private var isLandscapeHUDVisible = true
    @State private var isShowingMonitorIntro = true

    var body: some View {
        GeometryReader { screenProxy in
            let isPhoneLandscape = screenProxy.size.width > screenProxy.size.height
            let isFullBleedLandscape = isPhoneLandscape && controller.liveFrameImage != nil

            ZStack {
                Color.black.ignoresSafeArea()

                if isFullBleedLandscape {
                    monitorViewport(isPhoneLandscape: true)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isLandscapeHUDVisible.toggle()
                            }
                        }

                    if isLandscapeHUDVisible {
                        VStack(spacing: 0) {
                            topStatusBar
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                                .padding(.bottom, 6)
                                .background(Color.black.opacity(0.45))

                            Spacer()

                            bottomMonitorDock(isPhoneLandscape: true)
                        }
                        .transition(.opacity)
                    }
                } else {
                    VStack(spacing: 0) {
                        topStatusBar
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                            .padding(.bottom, 6)

                        monitorViewport(isPhoneLandscape: isPhoneLandscape)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()

                        bottomMonitorDock(isPhoneLandscape: isPhoneLandscape)
                    }
                }

                if let toast = controller.statusToast, !isShowingMonitorIntro {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.78), in: Capsule())
                            .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.5), lineWidth: 0.8))
                            .padding(.bottom, isFullBleedLandscape ? 116 : 180)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                if isShowingMonitorIntro {
                    CanonMonitorIntroOverlay(isPhoneLandscape: isPhoneLandscape) {
                        isShowingMonitorIntro = false
                    }
                    .zIndex(10)
                }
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
                        Text(controller.lastFrameKB > 0
                             ? "\(Int(controller.telemetry.liveFPS.rounded()))fps · \(controller.lastFrameKB)KB"
                             : "\(Int(controller.telemetry.liveFPS.rounded()))fps")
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

    private func monitorViewport(isPhoneLandscape: Bool) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let isCameraPortrait = controller.isCameraFramePortrait
            let shouldCropFill = isPhoneLandscape && isCameraPortrait && controller.overlayConfig.landscapePortraitFillCrop

            ZStack {
                Color(white: 0.05)

                if let image = controller.liveFrameImage {
                    Group {
                        if shouldCropFill {
                            // Phone landscape + Camera portrait: center-crop fill to utilize widescreen
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        } else {
                            // Phone portrait + Camera portrait (max vertical FOV) or matching orientation: full uncropped fit
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                        }
                    }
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

                    // Live Camera AF Focus / Tracking Reticle Overlay
                    if controller.overlayConfig.showAFOverlay && !controller.afFrames.isEmpty {
                        monitorAFOverlay(
                            imageSize: image.size,
                            viewportSize: size,
                            shouldCropFill: shouldCropFill
                        )
                        .scaleEffect(zoomScale)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .allowsHitTesting(false)
                    }

                    // Top-Left Active AF Lock / LUT / Orientation / Zoom Badge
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

                                if controller.overlayConfig.showAFOverlay, let afLabel = controller.primaryAFStatus.badgeLabel {
                                    let afColor = afStatusColor(controller.primaryAFStatus)
                                    HStack(spacing: 4) {
                                        Circle().fill(afColor).frame(width: 6, height: 6)
                                        Text(afLabel)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(afColor.opacity(controller.primaryAFStatus == .locked ? 0.34 : 0.22), in: Capsule())
                                    .overlay(Capsule().stroke(afColor.opacity(0.9), lineWidth: 0.9))
                                }

                                if isCameraPortrait {
                                    Text(shouldCropFill ? "竖屏信号 · 横屏裁剪" : "竖屏信号 · 完整画幅")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.black.opacity(0.58), in: Capsule())
                                        .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.7))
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
                        .padding(.horizontal, 10)
                        .padding(.top, isPhoneLandscape && isLandscapeHUDVisible ? 52 : 10)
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
                    Text("蓝牙遥控已连接 · 免连 Wi-Fi 操控快门与录像")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VeyoTheme.accent)
                }
                .padding(.top, 12)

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
                        if controller.transportMode == .bluetooth {
                            Button {
                                controller.startWiFiMonitorMode()
                            } label: {
                                Label("改用 Wi-Fi 实时监看（需连相机 Wi-Fi）", systemImage: "wifi")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(VeyoTheme.onAccent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(VeyoTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                controller.startBluetoothRemoteMode()
                            } label: {
                                Label("改用蓝牙遥控（免连 Wi-Fi）", systemImage: "dot.radiowaves.left.and.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Color.white.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        // Mode 1: Bluetooth Remote (Shutter / REC only, no Wi-Fi needed)
                        Button {
                            controller.startBluetoothRemoteMode()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                                    .frame(width: 36, height: 36)
                                    .background(VeyoTheme.accent.opacity(0.16), in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("蓝牙遥控（快门 / 录像）")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.white)
                                    Text("免连 Wi-Fi · 直接控制快门、2秒延时与录像")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.68))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .padding(14)
                            .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.9))
                        }
                        .buttonStyle(.plain)

                        // Mode 2: Wi-Fi LiveView Monitor (requires camera Wi-Fi)
                        Button {
                            controller.startWiFiMonitorMode()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "wifi")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.onAccent)
                                    .frame(width: 36, height: 36)
                                    .background(VeyoTheme.accent, in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Wi-Fi 实时监看")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.white)
                                    Text("实时取景、横竖屏自适应与 LUT 还原 · 必须先连相机 Wi-Fi")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                            }
                            .padding(14)
                            .background(VeyoTheme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeyoTheme.accent.opacity(0.6), lineWidth: 1.0))
                        }
                        .buttonStyle(.plain)

                        // Live Wi-Fi status reminder pill
                        HStack(spacing: 6) {
                            Image(systemName: controller.isOnCameraWiFi ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(controller.isOnCameraWiFi ? Color.green : Color.orange)
                            if let ip = controller.currentWiFiIP, controller.isOnCameraWiFi {
                                Text("已检测到相机 Wi-Fi（\(ip)），可直接进入实时监看")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.85))
                            } else {
                                Text("使用 Wi-Fi 监看前，请先将手机连入相机「遥控 (EOS Utility)」Wi-Fi 热点")
                                    .font(.caption2)
                                    .foregroundStyle(Color.orange.opacity(0.95))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background((controller.isOnCameraWiFi ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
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
            "选择「蓝牙遥控」免连 Wi-Fi 控制快门与录像，或选择「Wi-Fi 实时监看」获取低延迟取景画面。"
        }
    }

    private func afStatusColor(_ status: CameraAFStatus) -> Color {
        switch status {
        case .locked: Color(red: 0.16, green: 0.88, blue: 0.42)
        case .tracking: VeyoTheme.accent
        case .failed: Color.red
        case .standby: Color.white.opacity(0.85)
        case .inactive: Color.clear
        }
    }

    private func rotatedNormalizedRect(_ rect: CGRect, quarterTurns: Int) -> CGRect {
        let turns = ((quarterTurns % 4) + 4) % 4
        switch turns {
        case 1: // 90° CW
            return CGRect(x: 1.0 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        case 2: // 180°
            return CGRect(x: 1.0 - rect.maxX, y: 1.0 - rect.maxY, width: rect.width, height: rect.height)
        case 3: // 270° CW
            return CGRect(x: rect.minY, y: 1.0 - rect.maxX, width: rect.height, height: rect.width)
        default:
            return rect
        }
    }

    private func monitorAFOverlay(imageSize: CGSize, viewportSize: CGSize, shouldCropFill: Bool) -> some View {
        let imgW = max(1, imageSize.width)
        let imgH = max(1, imageSize.height)
        let scale = shouldCropFill
            ? max(viewportSize.width / imgW, viewportSize.height / imgH)
            : min(viewportSize.width / imgW, viewportSize.height / imgH)
        let drawnW = imgW * scale
        let drawnH = imgH * scale
        let originX = (viewportSize.width - drawnW) * 0.5
        let originY = (viewportSize.height - drawnH) * 0.5
        let turns = controller.overlayConfig.rotationQuarterTurns

        return Canvas { ctx, _ in
            for frame in controller.afFrames {
                let norm = rotatedNormalizedRect(frame.normalizedRect, quarterTurns: turns)
                let box = CGRect(
                    x: originX + norm.minX * drawnW,
                    y: originY + norm.minY * drawnH,
                    width: max(22, norm.width * drawnW),
                    height: max(22, norm.height * drawnH)
                )
                let color = afStatusColor(frame.status)
                let corner = min(14, min(box.width, box.height) * 0.28)
                let lineW: CGFloat = frame.status == .locked ? 2.4 : (frame.isPrimary ? 2.0 : 1.3)

                var brackets = Path()
                // Top-left
                brackets.move(to: CGPoint(x: box.minX, y: box.minY + corner))
                brackets.addLine(to: CGPoint(x: box.minX, y: box.minY))
                brackets.addLine(to: CGPoint(x: box.minX + corner, y: box.minY))
                // Top-right
                brackets.move(to: CGPoint(x: box.maxX - corner, y: box.minY))
                brackets.addLine(to: CGPoint(x: box.maxX, y: box.minY))
                brackets.addLine(to: CGPoint(x: box.maxX, y: box.minY + corner))
                // Bottom-right
                brackets.move(to: CGPoint(x: box.maxX, y: box.maxY - corner))
                brackets.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                brackets.addLine(to: CGPoint(x: box.maxX - corner, y: box.maxY))
                // Bottom-left
                brackets.move(to: CGPoint(x: box.minX + corner, y: box.maxY))
                brackets.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                brackets.addLine(to: CGPoint(x: box.minX, y: box.maxY - corner))

                if frame.status == .locked {
                    ctx.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(color.opacity(0.10)))
                }
                ctx.stroke(brackets, with: .color(Color.black.opacity(0.55)), lineWidth: lineW + 1.5)
                ctx.stroke(brackets, with: .color(color), lineWidth: lineW)
            }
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

    private func bottomMonitorDock(isPhoneLandscape: Bool) -> some View {
        VStack(spacing: isPhoneLandscape ? 6 : 8) {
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
                    if controller.transportMode == .ccapi {
                        monitorToolChip(
                            icon: controller.liveViewQuality == .smooth ? "hare.fill" : "sparkles.tv",
                            label: controller.liveViewQuality == .smooth ? "流畅" : "高清",
                            isActive: controller.liveViewQuality == .highQuality
                        ) {
                            let next: CameraLiveViewQuality = (controller.liveViewQuality == .smooth) ? .highQuality : .smooth
                            controller.setLiveViewQuality(next)
                        }
                    }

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

                    if isPhoneLandscape && controller.isCameraFramePortrait {
                        monitorToolChip(
                            icon: controller.overlayConfig.landscapePortraitFillCrop ? "crop" : "arrow.up.left.and.arrow.down.right",
                            label: controller.overlayConfig.landscapePortraitFillCrop ? "裁剪铺满" : "完整竖屏",
                            isActive: controller.overlayConfig.landscapePortraitFillCrop
                        ) {
                            controller.overlayConfig.landscapePortraitFillCrop.toggle()
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    }

                    monitorToolChip(
                        icon: "rotate.right",
                        label: controller.overlayConfig.rotationQuarterTurns == 0 ? "旋转" : "\(controller.overlayConfig.rotationQuarterTurns * 90)°",
                        isActive: controller.overlayConfig.rotationQuarterTurns != 0
                    ) {
                        controller.overlayConfig.rotationQuarterTurns = (controller.overlayConfig.rotationQuarterTurns + 1) % 4
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }

                    monitorToolChip(
                        icon: "viewfinder",
                        label: "对焦框",
                        isActive: controller.overlayConfig.showAFOverlay
                    ) {
                        controller.overlayConfig.showAFOverlay.toggle()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
        .background((isPhoneLandscape ? Color.black.opacity(0.55) : Color(white: 0.08)).ignoresSafeArea(edges: .bottom))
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
    private enum PrimaryMode: String, CaseIterable, Identifiable {
        case bluetooth = "蓝牙遥控"
        case wifi = "Wi-Fi 监看"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Bindable var controller: CanonMonitorController
    @State private var selectedTab: PrimaryMode = .wifi
    @State private var portText: String = "15740"
    @State private var showAdvancedOptions = false

    var body: some View {
        NavigationStack {
            List {
                Section("选择连接方式") {
                    Picker("连接方式", selection: $selectedTab) {
                        ForEach(PrimaryMode.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedTab) { _, newTab in
                        if newTab == .bluetooth {
                            controller.transportMode = .bluetooth
                            controller.startBluetoothScan()
                        } else {
                            controller.stopBluetoothScan()
                            controller.refreshWiFiStatus()
                            if controller.transportMode != .ccapi {
                                controller.transportMode = .ptpip
                                controller.portNumber = 15740
                                portText = "15740"
                            }
                        }
                    }

                    Text(selectedTab == .bluetooth
                         ? "蓝牙模式仅用于操控快门、录像、AF 对焦与变焦，无需连接相机 Wi-Fi。"
                         : "Wi-Fi 模式用于实时取景监看与 LUT 还原，使用前必须先将手机连入相机 Wi-Fi。")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }

                if selectedTab == .bluetooth {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(controller.bluetoothClient.isScanning ? "正在扫描附近蓝牙相机…" : "蓝牙扫描")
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
                            Text("暂未发现佳能相机。请在相机打开「连接至智能手机」或「连接无线遥控器」，保持在配对/待连状态。")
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
                                            Text(device.advertisesCanonService ? "已识别佳能蓝牙 · 信号 \(device.rssi) dBm" : "附近蓝牙设备 · 信号 \(device.rssi) dBm")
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
                        Text("附近佳能蓝牙相机（仅快门 / 录像遥控）")
                    }
                } else {
                    Section("Wi-Fi 连接状态与提醒") {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: controller.isOnCameraWiFi ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.title3)
                                .foregroundStyle(controller.isOnCameraWiFi ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(controller.isOnCameraWiFi ? "已连入相机 Wi-Fi 热点" : "必须先连接相机 Wi-Fi 才能使用")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(controller.isOnCameraWiFi ? Color.green : Color.orange)
                                if let ip = controller.currentWiFiIP {
                                    Text("当前手机 Wi-Fi IP：\(ip)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                } else {
                                    Text("当前未检测到 Wi-Fi 连接")
                                        .font(.caption2)
                                        .foregroundStyle(VeyoTheme.textSecondary)
                                }
                                Text("步骤：1. 相机打开「遥控 (EOS Utility)」热点 → 2. 从手机右上角下拉控制中心连入相机 Wi-Fi → 3. 点击下方立即连接。")
                                    .font(.caption2)
                                    .foregroundStyle(VeyoTheme.textSecondary)
                                    .padding(.top, 2)
                            }
                        }
                        .padding(.vertical, 4)

                        Button {
                            controller.refreshWiFiStatus()
                        } label: {
                            Label("刷新 Wi-Fi 检测状态", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.accent)
                        }
                    }

                    Section("合焦瞬间快照（对焦框适配）") {
                        if !controller.latestAFSnapshot.isEmpty {
                            Text(controller.latestAFSnapshot)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(VeyoTheme.accent)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = controller.latestAFSnapshot
                                controller.showToast("已复制合焦快照")
                            } label: {
                                Label("复制合焦快照", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                            }
                        } else {
                            Text("半按快门合焦或人脸追焦后会自动锁存（松手后也不会被清空），方便精准校准对焦框。")
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                    }

                    if !controller.latestLVDiagnostic.isEmpty {
                        Section("实时取景分段诊断（对焦框适配）") {
                            Text(controller.latestLVDiagnostic)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = controller.latestLVDiagnostic
                                controller.showToast("已复制取景分段日志")
                            } label: {
                                Label("复制分段日志", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(VeyoTheme.accent)
                            }
                        }
                    }

                    Section("相机地址（默认无需修改）") {
                        HStack {
                            Text("相机 IP")
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            TextField("192.168.1.2", text: $controller.hostAddress)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.footnote.monospaced())
                        }

                        HStack {
                            Text("端口")
                                .foregroundStyle(VeyoTheme.textSecondary)
                            Spacer()
                            TextField("15740", text: $portText)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.numberPad)
                                .font(.body.monospaced())
                                .onChange(of: portText) { _, newVal in
                                    if let p = Int(newVal), p > 0 {
                                        controller.portNumber = p
                                    }
                                }
                        }
                    }

                    Section {
                        DisclosureGroup("高级模式（CCAPI / 模拟 C-Log3 信号）", isExpanded: $showAdvancedOptions) {
                            Button {
                                controller.applyPreset(CameraMonitorPresetProfile.defaults[1])
                                portText = "443"
                                controller.connect()
                                dismiss()
                            } label: {
                                Label("使用 Canon CCAPI (HTTPS 443) 连接", systemImage: "wifi.router")
                                    .font(.subheadline)
                            }
                            Button {
                                controller.applyPreset(CameraMonitorPresetProfile.defaults.last!)
                                controller.connect()
                                dismiss()
                            } label: {
                                Label("启动模拟 C-Log3 测试信号", systemImage: "wand.and.rays")
                                    .font(.subheadline)
                            }
                        }
                        .font(.caption)
                    }
                }

                Section {
                    if selectedTab == .wifi {
                        Button {
                            controller.startWiFiMonitorMode()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text("立即连接 Wi-Fi 实时监看")
                                    .font(.headline)
                                    .foregroundStyle(VeyoTheme.onAccent)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                        .listRowBackground(VeyoTheme.accent)
                    } else if controller.bluetoothClient.hasSavedDevice {
                        Button {
                            controller.startBluetoothRemoteMode()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text("重连上次蓝牙相机（快门 / 录像）")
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
            .navigationTitle("连接相机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                controller.refreshWiFiStatus()
                selectedTab = (controller.transportMode == .bluetooth) ? .bluetooth : .wifi
                portText = controller.portNumber > 0 ? "\(controller.portNumber)" : "15740"
                if selectedTab == .bluetooth {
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

// MARK: - Monitor Opening Video Intro Overlay

private struct CanonMonitorIntroOverlay: View {
    let isPhoneLandscape: Bool
    let onFinished: () -> Void

    @State private var videoURL: URL?
    @State private var isDismissing = false
    @State private var hasCompleted = false

    private static let backdropColor = Color(red: 0.055, green: 0.06, blue: 0.065)

    var body: some View {
        ZStack {
            Self.backdropColor
                .ignoresSafeArea()

            if let videoURL {
                MonitorIntroVideoPlayerRepresentable(
                    url: videoURL,
                    isPhoneLandscape: isPhoneLandscape,
                    onPlaybackEnded: {
                        triggerDismiss(immediate: false)
                    }
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            // Full-screen hit target covering safe areas so tapping anywhere skips immediately.
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    triggerDismiss(immediate: true)
                }
        }
        .scaleEffect(isDismissing ? 1.03 : 1.0)
        .opacity(isDismissing ? 0.0 : 1.0)
        .allowsHitTesting(!isDismissing)
        .task {
            await prepareAndRunSafetyTimer()
        }
    }

    @MainActor
    private func prepareAndRunSafetyTimer() async {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])

        if let url = Self.resolveCachedVideoURL() {
            videoURL = url
            // Safety ceiling in case playback notification never fires (video is ~3.75s).
            try? await Task.sleep(for: .milliseconds(4400))
            triggerDismiss(immediate: false)
        } else {
            try? await Task.sleep(for: .milliseconds(150))
            triggerDismiss(immediate: true)
        }
    }

    @MainActor
    private func triggerDismiss(immediate: Bool) {
        guard !hasCompleted else { return }
        hasCompleted = true

        if immediate {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        let fadeDuration = immediate ? 0.16 : 0.32
        withAnimation(.easeOut(duration: fadeDuration)) {
            isDismissing = true
        }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(immediate ? 170 : 340))
            onFinished()
        }
    }

    private static func resolveCachedVideoURL() -> URL? {
        guard let dataAsset = NSDataAsset(name: "VeyoMonitorOpenVideo") else {
            return nil
        }
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let fileURL = cachesDir.appendingPathComponent("VeyoMonitorOpenVideo_v1.mp4")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let existingSize = attrs[.size] as? Int,
           existingSize == dataAsset.data.count {
            return fileURL
        }

        do {
            try dataAsset.data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }
}

private struct MonitorIntroVideoPlayerRepresentable: UIViewRepresentable {
    let url: URL
    let isPhoneLandscape: Bool
    let onPlaybackEnded: @MainActor @Sendable () -> Void

    private static let backdropUIColor = UIColor(red: 0.055, green: 0.06, blue: 0.065, alpha: 1.0)

    func makeCoordinator() -> Coordinator {
        Coordinator(onPlaybackEnded: onPlaybackEnded)
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = Self.backdropUIColor

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false

        view.playerLayer.player = player
        view.playerLayer.videoGravity = isPhoneLandscape ? .resizeAspect : .resizeAspectFill
        view.playerLayer.backgroundColor = Self.backdropUIColor.cgColor

        context.coordinator.attach(player: player, item: item)
        player.play()
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.playerLayer.videoGravity = isPhoneLandscape ? .resizeAspect : .resizeAspectFill
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.detach()
        uiView.playerLayer.player?.pause()
        uiView.playerLayer.player = nil
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    @MainActor
    final class Coordinator {
        private let onPlaybackEnded: @MainActor @Sendable () -> Void
        private var endObserver: NSObjectProtocol?
        private var player: AVPlayer?

        init(onPlaybackEnded: @MainActor @Sendable @escaping () -> Void) {
            self.onPlaybackEnded = onPlaybackEnded
        }

        func attach(player: AVPlayer, item: AVPlayerItem) {
            detach()
            self.player = player
            let callback = onPlaybackEnded
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    callback()
                }
            }
        }

        func detach() {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            player?.pause()
            player = nil
        }
    }
}
