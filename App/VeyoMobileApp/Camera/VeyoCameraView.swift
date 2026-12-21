import SwiftUI
import UIKit
import VeyoMobileCore

struct VeyoCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var viewModel: DarkroomViewModel
    @Bindable var controller: VeyoCameraController
    @State private var isShowingSettingsSheet = false
    @State private var isShowingApertureBar = false
    @State private var isShowingCanonMonitor = false
    @State private var isRightRailExpanded = true
    @Namespace private var modePillNamespace

    init(viewModel: DarkroomViewModel, controller: VeyoCameraController) {
        self._viewModel = Bindable(viewModel)
        self._controller = Bindable(controller)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                // Full-bleed edge-to-edge ultra-large viewfinder with floating translucent HUD
                fullBleedViewfinder
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                // Apple-style minimalist bottom bar: Thumbnail | Mode Pill | Flip Camera
                bottomModeBar
                    .zIndex(20)
            }

            // Branded optical aperture launch curtain while sensor warms up (isolated from root redraws)
            CameraLaunchCurtainView(controller: controller) {
                dismiss()
            }
            .zIndex(30)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task {
            await controller.start(viewModel: viewModel)
        }
        .onDisappear {
            controller.stop()
        }
        .onChange(of: scenePhase) { _, newPhase in
            controller.handleScenePhaseChange(newPhase)
        }
        .sheet(isPresented: $isShowingSettingsSheet) {
            cameraSettingsSheet
                .presentationDetents([.height(360)])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $isShowingCanonMonitor, onDismiss: {
            Task {
                await controller.start(viewModel: viewModel)
            }
        }) {
            CanonMonitorView(viewModel: viewModel)
        }
    }

    // MARK: - Full-Bleed Ultra-Large Viewfinder + Floating Watermark HUD

    private var fullBleedViewfinder: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if controller.isAuthorized {
                    CameraViewfinderStageView(
                        viewModel: viewModel,
                        controller: controller,
                        size: size
                    )
                    .zIndex(0)
                } else {
                    permissionFallbackView
                        .zIndex(0)
                }

                // Aspect ratio guide overlay (non-4:3 framing scrims)
                if controller.aspectRatio != .fourThree {
                    aspectRatioMaskOverlay(in: size, aspect: controller.aspectRatio)
                        .allowsHitTesting(false)
                }

                // Rule-of-thirds grid
                if controller.showGrid && controller.isAuthorized {
                    ruleOfThirdsGrid
                        .allowsHitTesting(false)
                }

                // Horizon level (isolated 20Hz redraw)
                CameraHorizonLevelOverlayView(controller: controller)
                    .allowsHitTesting(false)

                // Focus reticle + EV readout (isolated focus/EV redraw)
                CameraFocusReticleOverlayView(controller: controller, size: size)
                    .allowsHitTesting(false)

                // Subtle top & bottom gradient scrims for crisp floating watermark readability
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.48), Color.black.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 110)

                    Spacer()

                    LinearGradient(
                        colors: [Color.black.opacity(0.0), Color.black.opacity(0.56)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 220)
                }
                .allowsHitTesting(false)

                // Shutter flash blink (isolated redraw)
                CameraShutterFlashOverlayView(controller: controller)
                    .allowsHitTesting(false)

                // Floating Watermark HUD (Top-Left + Right Vertical Tool Rail + Bottom Dock)
                ZStack {
                    VStack(spacing: 0) {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 8) {
                                floatingTopLeftHUD
                                CameraSubStatusRowView(controller: controller)
                            }
                            Spacer(minLength: 8)
                            if !controller.isBeautyDrawerOpen {
                                rightSideToolRail
                                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 10)

                        Spacer()

                        floatingLowerHUD
                            .padding(.bottom, controller.isBeautyDrawerOpen ? 8 : 16)
                    }
                }
                .zIndex(10)
            }
        }
    }

    // MARK: - Floating Top-Left HUD & Right-Side Vertical Tool Rail (Douyin-Inspired Unobstructed Layout)

    private var floatingTopLeftHUD: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.black.opacity(0.36), in: Circle())
            }
            .buttonStyle(.plain)

            // Target album selector (translucent watermark pill)
            Menu {
                let photoProjects = viewModel.photoWorkflowProjects
                ForEach(photoProjects) { project in
                    Button {
                        controller.selectTargetProject(project)
                    } label: {
                        HStack {
                            Text(project.name)
                            if project.id == controller.targetProjectID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button {
                    let defaultProj = viewModel.ensureDefaultCameraProject()
                    controller.selectTargetProject(defaultProj)
                } label: {
                    Label("使用默认「微影相机」", systemImage: "camera.aperture")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "photo.stack")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text(controller.targetProjectName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.36), in: Capsule())
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                controller.stop()
                isShowingCanonMonitor = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "video.badge.waveform")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("监看")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.42), in: Capsule())
                .overlay(
                    Capsule().stroke(VeyoTheme.accent.opacity(0.55), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var rightSideToolRail: some View {
        VStack(spacing: 10) {
            // Flip Camera
            rightRailButton(icon: "arrow.triangle.2.circlepath", label: "翻转") {
                controller.toggleFrontBackCamera()
            }

            // Beauty & Face Slimming (primary right-side quick tool)
            rightRailButton(
                icon: "sparkles",
                label: "美颜",
                isHighlighted: controller.isBeautyDrawerOpen || controller.hasActiveBeautyEffects
            ) {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    controller.isBeautyDrawerOpen.toggle()
                    if controller.isBeautyDrawerOpen {
                        controller.isPresetDrawerOpen = false
                    }
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }

            // Hold-to-Compare A/B Original (visible whenever beauty or preset is active)
            if controller.hasActiveBeautyEffects || controller.selectedPresetID != nil {
                VStack(spacing: 4) {
                    Image(systemName: controller.isHoldingOriginalPreview ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(controller.isHoldingOriginalPreview ? VeyoTheme.ratingStar : VeyoTheme.accent)
                        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                    Text(controller.isHoldingOriginalPreview ? "原图" : "对比")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                }
                .frame(minWidth: 52, minHeight: 48)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.05, pressing: { pressing in
                    controller.setHoldingOriginalPreview(pressing)
                }, perform: {})
            }

            if isRightRailExpanded {
                // Live Film Presets
                rightRailButton(
                    icon: "camera.filters",
                    label: "滤镜",
                    isHighlighted: controller.isPresetDrawerOpen || controller.selectedPresetID != nil
                ) {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        controller.isPresetDrawerOpen.toggle()
                        if controller.isPresetDrawerOpen {
                            controller.isBeautyDrawerOpen = false
                        }
                    }
                    if controller.isPresetDrawerOpen {
                        controller.refreshLivePresetThumbnails(
                            builtIns: viewModel.builtInPresets,
                            userPresets: viewModel.activeUserPresets
                        )
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                // Flash
                if controller.supportsFlash {
                    rightRailButton(
                        icon: controller.flashMode.systemImage,
                        label: "闪光灯",
                        tint: controller.flashMode == .on ? VeyoTheme.ratingStar : .white
                    ) {
                        controller.cycleFlashMode()
                    }
                }

                // Format selector: HEIF / RAW / LIVE
                Menu {
                    ForEach(CameraCaptureFormat.allCases) { fmt in
                        let supported: Bool = switch fmt {
                        case .heif: true
                        case .raw: controller.supportsProRAW
                        case .live: controller.supportsLivePhoto
                        }
                        Button {
                            controller.selectFormat(fmt)
                        } label: {
                            HStack {
                                Text(supported ? fmt.displayName : "\(fmt.displayName)（当前镜头不支持）")
                                if controller.captureFormat == fmt {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .disabled(!supported)
                    }
                } label: {
                    VStack(spacing: 4) {
                        Text(controller.captureFormat.shortLabel)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(controller.captureFormat == .raw ? VeyoTheme.ratingStar : .white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(controller.captureFormat == .raw ? VeyoTheme.ratingStar.opacity(0.85) : .white.opacity(0.3), lineWidth: 0.85)
                            )
                        Text("格式")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                    }
                    .frame(minWidth: 52, minHeight: 48)
                    .contentShape(Rectangle())
                }

                // HDR
                rightRailButton(
                    icon: controller.isHDREnabled ? "sun.max.fill" : "sun.max",
                    label: "HDR",
                    isHighlighted: controller.isHDREnabled
                ) {
                    controller.isHDREnabled.toggle()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                // Settings
                rightRailButton(icon: "gearshape", label: "设置") {
                    isShowingSettingsSheet = true
                }
            }

            // Collapse / Expand rail button
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    isRightRailExpanded.toggle()
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: isRightRailExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 32, height: 32)
                        .background(Color.black.opacity(0.42), in: Circle())
                    Text(isRightRailExpanded ? "收起" : "更多")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.86))
                        .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                }
                .frame(minWidth: 52, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    private func rightRailButton(
        icon: String,
        label: String,
        isHighlighted: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(tint ?? (isHighlighted ? VeyoTheme.accent : .white))
                    .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                Text(label)
                    .font(.system(size: 11, weight: isHighlighted ? .bold : .medium))
                    .foregroundStyle(isHighlighted ? VeyoTheme.accent : .white.opacity(0.92))
                    .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
            }
            .frame(minWidth: 52, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Floating Lower-Viewfinder Watermark HUD

    private var floatingLowerHUD: some View {
        VStack(spacing: 12) {
            CameraStatusBannerView(controller: controller)

            // Optional aperture stop bar
            if isShowingApertureBar && controller.supportsPortraitDepth && controller.isPortraitDepthEnabled {
                apertureSelectorStrip
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Floating Pro manual panel (only in Pro mode, hides if beauty/preset drawer is open to preserve preview space)
            if controller.shootingMode == .pro && !controller.isPresetDrawerOpen && !controller.isBeautyDrawerOpen {
                CameraProControlPanelView(controller: controller)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Floating One-Tap Beauty (compact bottom dock, hides shutter so 80%+ of face stays unobstructed)
            if controller.isBeautyDrawerOpen {
                CameraBeautyDrawerView(controller: controller)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                if controller.isPresetDrawerOpen {
                    CameraLivePresetDrawerView(viewModel: viewModel, controller: controller)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    // Floating translucent Zoom Lens Strip (.5  1x  2  5)
                    CameraFloatingZoomStripView(controller: controller)
                }

                // Floating Shutter Row directly over bottom of preview (like Apple Camera)
                floatingShutterRow
                    .padding(.horizontal, 26)
            }
        }
    }

    private var floatingShutterRow: some View {
        HStack(alignment: .center) {
            // Left floating circle inside preview: Portrait Aperture / Depth (like Apple's bottom-left toggle)
            if controller.supportsPortraitDepth {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        if !controller.isPortraitDepthEnabled {
                            controller.togglePortraitDepth()
                            isShowingApertureBar = true
                        } else if !isShowingApertureBar {
                            isShowingApertureBar = true
                        } else {
                            isShowingApertureBar = false
                            controller.togglePortraitDepth()
                        }
                    }
                } label: {
                    VStack(spacing: 0) {
                        Image(systemName: "f.cursive")
                            .font(.system(size: 14, weight: .bold))
                        if controller.isPortraitDepthEnabled {
                            Text(controller.selectedApertureStop.compactLabel)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                        }
                    }
                    .foregroundStyle(controller.isPortraitDepthEnabled ? VeyoTheme.ratingStar : .white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.42), in: Circle())
                    .overlay(
                        Circle().stroke(
                            controller.isPortraitDepthEnabled ? VeyoTheme.ratingStar : .white.opacity(0.25),
                            lineWidth: controller.isPortraitDepthEnabled ? 1.5 : 0.75
                        )
                    )
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }

            Spacer()

            // Center: Iconic Apple-style Shutter Button
            Button {
                controller.triggerCapture(viewModel: viewModel)
            } label: {
                let ringColor: Color = switch controller.captureFormat {
                case .raw: VeyoTheme.ratingStar.opacity(0.92)
                case .live: VeyoTheme.accent.opacity(0.95)
                case .heif: Color.white.opacity(0.85)
                }
                ZStack {
                    Circle()
                        .stroke(ringColor, lineWidth: 4)
                        .frame(width: 76, height: 76)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    Circle()
                        .fill(controller.isCapturing ? VeyoTheme.accent : Color.white)
                        .frame(width: controller.isCapturing ? 58 : 64, height: controller.isCapturing ? 58 : 64)
                        .animation(.easeOut(duration: 0.1), value: controller.isCapturing)
                }
            }
            .buttonStyle(.plain)
            .disabled(!controller.isAuthorized || controller.isCapturing)

            Spacer()

            // Right floating circle inside preview: Live Presets / Styles (like Apple's Styles button)
            Button {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                    controller.isPresetDrawerOpen.toggle()
                    if controller.isPresetDrawerOpen {
                        controller.isBeautyDrawerOpen = false
                    }
                }
                if controller.isPresetDrawerOpen {
                    controller.refreshLivePresetThumbnails(
                        builtIns: viewModel.builtInPresets,
                        userPresets: viewModel.activeUserPresets
                    )
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                let hasPreset = controller.selectedPresetID != nil
                Image(systemName: "camera.filters")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(controller.isPresetDrawerOpen || hasPreset ? VeyoTheme.accent : .white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .overlay(
                        Circle().stroke(
                            (controller.isPresetDrawerOpen || hasPreset) ? VeyoTheme.accent : .white.opacity(0.3),
                            lineWidth: (controller.isPresetDrawerOpen || hasPreset) ? 1.8 : 0.75
                        )
                    )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Minimalist Bottom Bar (Apple Camera Style: Thumbnail | Mode Pill | Flip)

    private var bottomModeBar: some View {
        HStack(alignment: .center) {
            // Left: Last capture thumbnail -> jump straight into DarkroomView
            Button {
                guard let last = controller.lastCapture else { return }
                dismiss()
                Task { @MainActor in
                    await viewModel.openCapturedPhotoInDarkroom(projectID: last.projectID, entryID: last.entryID)
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    if let thumb = controller.lastCaptureThumbnail {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 46, height: 46)
                            .clipShape(Circle())
                            .overlay(
                                Circle().stroke(VeyoTheme.accent.opacity(0.9), lineWidth: 1.5)
                            )
                    } else {
                        Circle()
                            .fill(Color(white: 0.14))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Image(systemName: "photo")
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.45))
                            )
                    }

                    if controller.sessionCaptureCount > 0 {
                        Text("\(controller.sessionCaptureCount)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(VeyoTheme.accent, in: Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(controller.lastCapture == nil)

            Spacer()

            // Center: Apple-style glass pill mode switcher (普通 | 专业)
            HStack(spacing: 4) {
                ForEach(CameraShootingMode.allCases) { mode in
                    let isSelected = controller.shootingMode == mode
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            controller.shootingMode = mode
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text(mode.title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(isSelected ? VeyoTheme.ratingStar : .white.opacity(0.72))
                            .padding(.horizontal, 22)
                            .padding(.vertical, 9)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color(white: 0.22))
                                        .overlay(
                                            Capsule().stroke(.white.opacity(0.14), lineWidth: 0.75)
                                        )
                                        .matchedGeometryEffect(id: "cameraModePill", in: modePillNamespace)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Color(white: 0.11), in: Capsule())
            .overlay(
                Capsule().stroke(.white.opacity(0.08), lineWidth: 0.75)
            )

            Spacer()

            // Right: Flip front/back camera
            Button {
                controller.toggleFrontBackCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Color(white: 0.14), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Color.black.ignoresSafeArea(edges: .bottom))
    }

    // MARK: - Floating Frosted Sub-Panels

    private var apertureSelectorStrip: some View {
        HStack(spacing: 6) {
            Text("光圈")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(CameraApertureStop.allCases) { stop in
                        let selected = controller.selectedApertureStop == stop
                        Button {
                            controller.selectedApertureStop = stop
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            Text(stop.label)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(selected ? VeyoTheme.onAccent : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? VeyoTheme.ratingStar : Color.white.opacity(0.14),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.14), lineWidth: 0.75)
        )
        .padding(.horizontal, 14)
    }

    // MARK: - Viewfinder Overlays

    private var permissionFallbackView: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill")
                .font(.system(size: 36))
                .foregroundStyle(VeyoTheme.textMuted)
            Text(controller.permissionDeniedMessage ?? "正在启动相机…")
                .font(.subheadline)
                .foregroundStyle(VeyoTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if controller.permissionDeniedMessage != nil {
                Button("前往系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(VeyoTheme.accent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private func aspectRatioMaskOverlay(in size: CGSize, aspect: CameraAspectRatio) -> some View {
        let targetRatio = aspect.portraitWidthOverHeight
        let currentRatio = size.width / max(1, size.height)
        return ZStack {
            if targetRatio > currentRatio {
                let activeHeight = size.width / targetRatio
                let barHeight = max(0, (size.height - activeHeight) * 0.5)
                VStack(spacing: 0) {
                    Color.black.opacity(0.45).frame(height: barHeight)
                    Rectangle().fill(Color.white.opacity(0.28)).frame(height: 0.6)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.28)).frame(height: 0.6)
                    Color.black.opacity(0.45).frame(height: barHeight)
                }
            } else {
                let activeWidth = size.height * targetRatio
                let barWidth = max(0, (size.width - activeWidth) * 0.5)
                HStack(spacing: 0) {
                    Color.black.opacity(0.45).frame(width: barWidth)
                    Rectangle().fill(Color.white.opacity(0.28)).frame(width: 0.6)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.28)).frame(width: 0.6)
                    Color.black.opacity(0.45).frame(width: barWidth)
                }
            }
        }
    }

    private var ruleOfThirdsGrid: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            Path { path in
                path.move(to: CGPoint(x: w / 3, y: 0))
                path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: w * 2 / 3, y: 0))
                path.addLine(to: CGPoint(x: w * 2 / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3))
                path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: h * 2 / 3))
                path.addLine(to: CGPoint(x: w, y: h * 2 / 3))
            }
            .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
        }
    }

    // MARK: - Camera Settings Sheet

    private var cameraSettingsSheet: some View {
        NavigationStack {
            List {
                Section("画幅比例") {
                    Picker("画幅", selection: $controller.aspectRatio) {
                        ForEach(CameraAspectRatio.allCases) { ratio in
                            Text(ratio.label).tag(ratio)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("构图辅助") {
                    Toggle("三分网格线", isOn: $controller.showGrid)
                        .tint(VeyoTheme.accent)
                    Toggle("水平仪", isOn: $controller.showLevel)
                        .tint(VeyoTheme.accent)
                }

                Section {
                    Toggle("同时直出带滤镜成片", isOn: $controller.alsoSaveBakedPresetCopy)
                        .tint(VeyoTheme.accent)
                } header: {
                    Text("预设与相册工作流")
                } footer: {
                    Text("默认仅保存无损原片到系统相册并在「\(controller.targetProjectName)」中挂载预设配方；开启后将额外渲染一张带滤镜的成片到系统相册。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(VeyoTheme.canvas)
            .navigationTitle("微影相机设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { isShowingSettingsSheet = false }
                }
            }
        }
    }
}

// MARK: - Isolated High-Frequency Camera Subviews (Plan C)

private struct CameraViewfinderStageView: View {
    let viewModel: DarkroomViewModel
    let controller: VeyoCameraController
    let size: CGSize
    @State private var evDragStartBias: Double = 0

    var body: some View {
        ZStack {
            VeyoCameraViewfinderView(
                previewLayer: controller.previewLayer,
                photoEngine: viewModel.photoEngine,
                previewState: controller.previewState,
                isHDREnabled: controller.isHDREnabled,
                showsPresetOverlay: controller.hasLiveGPUEffects,
                onViewfinderMounted: {
                    controller.startupMetrics.recordViewfinderMounted()
                }
            )
            .allowsHitTesting(false)

            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            if controller.isBeautyDrawerOpen || controller.isPresetDrawerOpen {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                    controller.isBeautyDrawerOpen = false
                                    controller.isPresetDrawerOpen = false
                                }
                                return
                            }
                            let norm = CGPoint(
                                x: min(max(value.location.x / max(1, size.width), 0), 1),
                                y: min(max(value.location.y / max(1, size.height), 0), 1)
                            )
                            controller.tapToFocus(atNormalizedPoint: norm, lock: false)
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            controller.updatePinchZoom(scale: value)
                        }
                        .onEnded { _ in
                            controller.beginPinchZoom()
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { value in
                            guard controller.focusPointNormalized != nil else { return }
                            if !controller.isDraggingEV {
                                controller.isDraggingEV = true
                                evDragStartBias = controller.evBias
                            }
                            let deltaY = -Double(value.translation.height) / 140.0
                            controller.adjustEVBias(evDragStartBias + deltaY * 2.0)
                        }
                        .onEnded { _ in
                            controller.isDraggingEV = false
                        }
                )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

private struct CameraHorizonLevelOverlayView: View {
    let controller: VeyoCameraController

    var body: some View {
        if controller.showLevel && controller.isAuthorized {
            let isLevel = abs(controller.rollDegrees) < 1.2
            ZStack {
                HStack(spacing: 54) {
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 14, height: 1)
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 14, height: 1)
                }
                Rectangle()
                    .fill(isLevel ? VeyoTheme.ratingStar : Color.white.opacity(0.8))
                    .frame(width: 44, height: isLevel ? 1.8 : 1.1)
                    .rotationEffect(.degrees(-controller.rollDegrees))
                    .animation(.linear(duration: 0.06), value: controller.rollDegrees)
            }
        }
    }
}

private struct CameraFocusReticleOverlayView: View {
    let controller: VeyoCameraController
    let size: CGSize

    var body: some View {
        if let normalized = controller.focusPointNormalized {
            let x = normalized.x * size.width
            let y = normalized.y * size.height
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(VeyoTheme.ratingStar, lineWidth: 1.5)
                        .frame(width: 68, height: 68)
                    if controller.isFocusLocked {
                        Text("AE/AF 锁定")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(VeyoTheme.ratingStar, in: Capsule())
                            .offset(y: -44)
                    }
                }
                if abs(controller.evBias) > 0.05 || controller.isDraggingEV {
                    Text(String(format: "EV %+.1f", controller.evBias))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.ratingStar)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.6), in: Capsule())
                }
            }
            .position(x: x, y: y)
        }
    }
}

private struct CameraShutterFlashOverlayView: View {
    let controller: VeyoCameraController

    var body: some View {
        if controller.shutterFlashOpacity > 0.01 {
            Color.black.opacity(controller.shutterFlashOpacity)
        }
    }
}

private struct CameraSubStatusRowView: View {
    let controller: VeyoCameraController

    var body: some View {
        if controller.selectedPresetID != nil || controller.hasActiveBeautyEffects || controller.shootingMode == .pro || controller.isPortraitDepthEnabled {
            HStack(spacing: 8) {
                if controller.selectedPresetID != nil {
                    CameraActivePresetBadgeView(controller: controller)
                }
                if controller.hasActiveBeautyEffects {
                    CameraActiveBeautyBadgeView(controller: controller)
                }
                if controller.isPortraitDepthEnabled {
                    HStack(spacing: 4) {
                        Image(systemName: "f.cursive.circle.fill")
                            .font(.system(size: 11))
                        Text(controller.selectedApertureStop.label)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.ratingStar, in: Capsule())
                }
                Spacer()
                if controller.shootingMode == .pro {
                    CameraProTelemetryBadgeView(controller: controller)
                }
            }
        }
    }
}

private struct CameraActivePresetBadgeView: View {
    let controller: VeyoCameraController

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(VeyoTheme.accent)
                .frame(width: 6, height: 6)
            Text(controller.isHoldingOriginalPreview ? "原片对比" : "\(controller.selectedPresetName) · \(Int((controller.presetIntensity * 100).rounded()))%")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.48), in: Capsule())
        .overlay(
            Capsule().stroke(VeyoTheme.accent.opacity(0.65), lineWidth: 0.75)
        )
        .onLongPressGesture(minimumDuration: 0.08, pressing: { pressing in
            controller.setHoldingOriginalPreview(pressing)
        }, perform: {})
    }
}

private struct CameraProTelemetryBadgeView: View {
    let controller: VeyoCameraController

    var body: some View {
        let t = controller.telemetry
        HStack(spacing: 6) {
            Text((controller.isPortraitDepthEnabled && !controller.selectedApertureStop.isAuto) ? controller.selectedApertureStop.label : t.formattedAperture)
            Text("ISO \(Int(t.iso.rounded()))")
            Text(t.formattedShutter)
            Text("\(Int(t.whiteBalanceKelvin.rounded()))K")
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.45), in: Capsule())
    }
}

private struct CameraStatusBannerView: View {
    let controller: VeyoCameraController

    var body: some View {
        if let msg = controller.statusMessage {
            Text(msg)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.62), in: Capsule())
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

private struct CameraFloatingZoomStripView: View {
    let controller: VeyoCameraController

    var body: some View {
        HStack(spacing: 8) {
            ForEach(controller.zoomPresets) { preset in
                let isSelected = abs(controller.currentDisplayZoom - preset.displayFactor) < 0.15
                Button {
                    controller.selectZoomPreset(preset)
                } label: {
                    Text(isSelected ? formattedZoomLabel(controller.currentDisplayZoom) : preset.label)
                        .font(.system(size: isSelected ? 12 : 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(isSelected ? VeyoTheme.ratingStar : .white.opacity(0.9))
                        .frame(width: isSelected ? 38 : 30, height: isSelected ? 38 : 30)
                        .background(
                            isSelected ? Color.black.opacity(0.55) : Color.black.opacity(0.24),
                            in: Circle()
                        )
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func formattedZoomLabel(_ factor: CGFloat) -> String {
        if factor < 0.95 {
            return String(format: "%.1fx", factor)
        }
        if abs(factor - factor.rounded()) < 0.08 {
            return "\(Int(factor.rounded()))x"
        }
        return String(format: "%.1fx", factor)
    }
}

private struct CameraProControlPanelView: View {
    let controller: VeyoCameraController

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(CameraProParameter.allCases) { param in
                    let isSelected = controller.activeProParameter == param
                    let isManual = isProParamManual(param)
                    Button {
                        controller.activeProParameter = param
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        VStack(spacing: 2) {
                            HStack(spacing: 3) {
                                Text(param.shortLabel)
                                    .font(.system(size: 10, weight: .bold))
                                if isManual {
                                    Circle()
                                        .fill(VeyoTheme.accent)
                                        .frame(width: 4, height: 4)
                                }
                            }
                            Text(proParamDisplayValue(param))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? VeyoTheme.accent : Color.white.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    controller.resetActiveProParameterToAuto()
                } label: {
                    Text("AUTO")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 9)
                        .background(VeyoTheme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            proParameterSlider
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.15), lineWidth: 0.75)
        )
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var proParameterSlider: some View {
        switch controller.activeProParameter {
        case .ev:
            VeyoPrecisionSlider(
                value: Binding(
                    get: { controller.evBias },
                    set: { controller.adjustEVBias($0) }
                ),
                range: controller.minEV...controller.maxEV,
                step: 0.1
            )
        case .iso:
            VeyoPrecisionSlider(
                value: Binding(
                    get: { controller.manualISO },
                    set: { controller.adjustManualISO($0) }
                ),
                range: controller.minISO...max(controller.minISO + 50, min(controller.maxISO, 6400))
            )
        case .shutter:
            let minLog = log2(max(1.0 / 8000.0, controller.minShutterSeconds))
            let maxLog = log2(max(controller.minShutterSeconds * 2, min(0.5, controller.maxShutterSeconds)))
            VeyoPrecisionSlider(
                value: Binding(
                    get: {
                        let clamped = min(max(controller.manualShutterSeconds, pow(2, minLog)), pow(2, maxLog))
                        return log2(clamped)
                    },
                    set: { controller.adjustManualShutter(pow(2, $0)) }
                ),
                range: minLog...maxLog
            )
        case .whiteBalance:
            VeyoPrecisionSlider(
                value: Binding(
                    get: { controller.manualWBKelvin },
                    set: { controller.adjustManualWB($0) }
                ),
                range: 2500...8500,
                step: 50
            )
        case .focus:
            VeyoPrecisionSlider(
                value: Binding(
                    get: { controller.manualFocusPosition },
                    set: { controller.adjustManualFocus($0) }
                ),
                range: 0.0...1.0
            )
        }
    }

    private func isProParamManual(_ param: CameraProParameter) -> Bool {
        switch param {
        case .ev: abs(controller.evBias) > 0.05
        case .iso, .shutter: controller.isManualExposure
        case .whiteBalance: controller.isManualWhiteBalance
        case .focus: controller.isManualFocus
        }
    }

    private func proParamDisplayValue(_ param: CameraProParameter) -> String {
        switch param {
        case .ev:
            return String(format: "%+.1f", controller.evBias)
        case .iso:
            return controller.isManualExposure ? "\(Int(controller.manualISO.rounded()))" : "AUTO"
        case .shutter:
            if !controller.isManualExposure { return "AUTO" }
            if controller.manualShutterSeconds >= 0.5 {
                return String(format: "%.1f\"", controller.manualShutterSeconds)
            }
            let denom = max(1, Int((1.0 / max(1e-5, controller.manualShutterSeconds)).rounded()))
            return "1/\(denom)"
        case .whiteBalance:
            return controller.isManualWhiteBalance ? "\(Int(controller.manualWBKelvin.rounded()))K" : "AUTO"
        case .focus:
            return controller.isManualFocus ? String(format: "%.2f", controller.manualFocusPosition) : "AF"
        }
    }
}

private struct CameraLivePresetDrawerView: View {
    let viewModel: DarkroomViewModel
    let controller: VeyoCameraController

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    controller.selectOriginalPreset()
                } label: {
                    Text("原片")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(controller.selectedPresetID == nil ? VeyoTheme.onAccent : .white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            controller.selectedPresetID == nil ? VeyoTheme.accent : Color.white.opacity(0.14),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                ForEach(CameraPresetCategory.allCases) { category in
                    let isSelected = controller.presetCategory == category
                    Button {
                        controller.presetCategory = category
                    } label: {
                        Text(category.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.55))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? Color.white.opacity(0.18) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if controller.selectedPresetID != nil {
                    Text("\(Int((controller.presetIntensity * 100).rounded()))%")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                }
            }

            if controller.selectedPresetID != nil {
                VeyoPrecisionSlider(
                    value: Binding(
                        get: { controller.presetIntensity },
                        set: { controller.updatePresetIntensity($0) }
                    ),
                    range: 0.0...1.0,
                    showsTicks: false
                )
            }

            let items: [PhotoPreset] = controller.presetCategory == .builtIn
                ? viewModel.builtInPresets
                : viewModel.activeUserPresets

            if items.isEmpty {
                Text("暂无自定义预设，可在照片暗房中保存或从电脑同步。")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(height: 76)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(items) { preset in
                            presetCard(preset)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.15), lineWidth: 0.75)
        )
        .padding(.horizontal, 14)
        .onAppear {
            controller.refreshLivePresetThumbnails(
                builtIns: viewModel.builtInPresets,
                userPresets: viewModel.activeUserPresets
            )
        }
    }

    private func presetCard(_ preset: PhotoPreset) -> some View {
        let isSelected = controller.selectedPresetID == preset.id
        return Button {
            controller.selectPreset(preset)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    if let thumb = controller.livePresetThumbnails[preset.id] {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        LinearGradient(
                            colors: [Color.white.opacity(0.15), Color.black.opacity(0.4)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "camera.filters")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isSelected ? VeyoTheme.accent : .white.opacity(0.2), lineWidth: isSelected ? 2 : 0.75)
                )

                Text(preset.name)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? VeyoTheme.accent : .white.opacity(0.85))
                    .lineLimit(1)
                    .frame(width: 60)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Branded Optical Launch Curtain

private struct CameraLaunchCurtainView: View {
    let controller: VeyoCameraController
    let onDismiss: () -> Void

    @State private var hasCompletedInitialWarmup = false
    @State private var isBreathing = false
    @State private var isSpinning = false
    @State private var isSweeping = false

    private var isVisible: Bool {
        !hasCompletedInitialWarmup
            && controller.permissionDeniedMessage == nil
            && !controller.hasLivePreviewFrame
    }

    var body: some View {
        Group {
            if isVisible {
                ZStack {
                    Color(red: 11.0 / 255.0, green: 13.0 / 255.0, blue: 15.0 / 255.0)
                        .ignoresSafeArea()

                    GeometryReader { proxy in
                        Image("VeyoCameraLaunchArt")
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .scaleEffect(isBreathing ? 1.03 : 1.0)
                            .opacity(isBreathing ? 1.0 : 0.92)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    // Subtle vignette for crisp typography contrast in the lower negative space
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.26),
                            Color.clear,
                            Color.black.opacity(0.78)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    VStack(spacing: 0) {
                        // Always-tappable top-left dismiss button so users can back out instantly
                        HStack {
                            Button(action: onDismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .frame(width: 34, height: 34)
                                    .background(Color.black.opacity(0.45), in: Circle())
                                    .overlay(
                                        Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.75)
                                    )
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                        Spacer()

                        // Brand lockup (English + Chinese) & bespoke optical camera loading animation
                        VStack(spacing: 22) {
                            VStack(spacing: 8) {
                                Text("VEYO")
                                    .font(.system(size: 32, weight: .semibold, design: .default))
                                    .tracking(8)
                                    .foregroundStyle(.white)
                                    .shadow(color: VeyoTheme.accent.opacity(0.32), radius: 14, y: 0)

                                HStack(spacing: 10) {
                                    Rectangle()
                                        .fill(VeyoTheme.accent.opacity(0.65))
                                        .frame(width: 16, height: 1)

                                    Text("微 影")
                                        .font(.system(size: 16, weight: .medium))
                                        .tracking(6)
                                        .foregroundStyle(.white.opacity(0.86))

                                    Rectangle()
                                        .fill(VeyoTheme.accent.opacity(0.65))
                                        .frame(width: 16, height: 1)
                                }
                            }

                            // Custom optical aperture spin + cyan light-sweep loading animation
                            VStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .stroke(Color.white.opacity(0.12), lineWidth: 1.5)
                                        .frame(width: 34, height: 34)

                                    Circle()
                                        .trim(from: 0.0, to: 0.34)
                                        .stroke(
                                            AngularGradient(
                                                colors: [VeyoTheme.accent.opacity(0.05), VeyoTheme.accent],
                                                center: .center
                                            ),
                                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                                        )
                                        .frame(width: 34, height: 34)
                                        .rotationEffect(.degrees(isSpinning ? 360 : 0))

                                    Image(systemName: "camera.aperture")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(VeyoTheme.accent.opacity(0.95))
                                        .rotationEffect(.degrees(isSpinning ? -180 : 0))
                                        .scaleEffect(isBreathing ? 1.06 : 0.94)
                                }

                                // Sleek optical light-sweep rail
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.14))
                                        .frame(width: 148, height: 2.5)

                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [
                                                    VeyoTheme.accent.opacity(0.0),
                                                    VeyoTheme.accent,
                                                    Color.white.opacity(0.95),
                                                    VeyoTheme.accent.opacity(0.0)
                                                ],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: 62, height: 2.5)
                                        .shadow(color: VeyoTheme.accent.opacity(0.85), radius: 6)
                                        .offset(x: isSweeping ? 86 : 0)
                                }
                                .frame(width: 148, height: 4)
                                .clipped()

                                Text("相机载入中…")
                                    .font(.system(size: 12, weight: .medium))
                                    .tracking(1.6)
                                    .foregroundStyle(.white.opacity(0.62))
                            }
                        }
                        .padding(.bottom, 56)
                        .allowsHitTesting(false)
                    }
                }
                .transition(.opacity)
                .onAppear {
                    withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                        isBreathing = true
                    }
                    withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                        isSpinning = true
                    }
                    withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                        isSweeping = true
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.28), value: isVisible)
        .onChange(of: controller.hasLivePreviewFrame) { _, hasFrame in
            if hasFrame && !hasCompletedInitialWarmup {
                hasCompletedInitialWarmup = true
            }
        }
    }
}

// MARK: - One-Tap Beauty & Face Slimming Floating Controls

private struct CameraActiveBeautyBadgeView: View {
    let controller: VeyoCameraController

    private var summaryText: String {
        if controller.isHoldingOriginalPreview {
            return "原片对比"
        }
        if let look = controller.selectedBeautyLook {
            return "\(look.title) · \(Int((controller.beautyMasterIntensity * 100).rounded()))%"
        }
        var parts: [String] = []
        if controller.isBeautyEnabled {
            parts.append("美颜 \(Int((controller.beautyIntensity * 100).rounded()))%")
        }
        if controller.isBeautyMakeupEnabled {
            parts.append("微妆 \(Int((controller.beautyMakeupIntensity * 100).rounded()))%")
        }
        if controller.isFaceSlimEnabled {
            parts.append("瘦脸 \(Int((controller.faceSlimIntensity * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(VeyoTheme.accent)
            Text(summaryText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.48), in: Capsule())
        .overlay(
            Capsule().stroke(VeyoTheme.accent.opacity(0.65), lineWidth: 0.75)
        )
        .onLongPressGesture(minimumDuration: 0.08, pressing: { pressing in
            controller.setHoldingOriginalPreview(pressing)
        }, perform: {})
    }
}

private enum BeautyControlTab: String, CaseIterable, Identifiable {
    case look
    case skin
    case makeup
    case slim

    var id: String { rawValue }

    var title: String {
        switch self {
        case .look: "风格"
        case .skin: "磨皮"
        case .makeup: "微妆"
        case .slim: "瘦脸"
        }
    }
}

private struct CameraBeautyDrawerView: View {
    let controller: VeyoCameraController
    @State private var activeTab: BeautyControlTab = .look

    private var activeSliderConfig: (label: String, value: Double, setter: (Double) -> Void)? {
        switch activeTab {
        case .look:
            guard controller.selectedBeautyLook != nil else { return nil }
            return ("强度", controller.beautyMasterIntensity, { controller.updateBeautyMasterIntensity($0) })
        case .skin:
            guard controller.isBeautyEnabled else { return nil }
            return ("磨皮", controller.beautyIntensity, { controller.updateBeautyIntensity($0) })
        case .makeup:
            guard controller.isBeautyMakeupEnabled else { return nil }
            return ("微妆", controller.beautyMakeupIntensity, { controller.updateMakeupIntensity($0) })
        case .slim:
            guard controller.isFaceSlimEnabled else { return nil }
            return ("瘦脸", controller.faceSlimIntensity, { controller.updateFaceSlimIntensity($0) })
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            // 1. Floating single-slider + right-side Hold-to-Compare row (transparent, zero face obstruction)
            HStack(spacing: 10) {
                if let cfg = activeSliderConfig {
                    HStack(spacing: 8) {
                        Text("\(cfg.label) \(Int((cfg.value * 100).rounded()))")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .frame(width: 58, alignment: .leading)
                            .shadow(color: .black.opacity(0.6), radius: 2, y: 1)

                        VeyoPrecisionSlider(
                            value: Binding(get: { cfg.value }, set: cfg.setter),
                            range: 0.0...1.0,
                            showsTicks: false
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.36), in: Capsule())
                } else {
                    Spacer()
                }

                // Prominent Hold-to-Compare A/B button on the right edge
                if controller.hasActiveBeautyEffects {
                    HStack(spacing: 4) {
                        Image(systemName: controller.isHoldingOriginalPreview ? "eye.slash.fill" : "eye.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(controller.isHoldingOriginalPreview ? "原图" : "对比")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(controller.isHoldingOriginalPreview ? VeyoTheme.onAccent : .white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        controller.isHoldingOriginalPreview ? VeyoTheme.ratingStar : Color.black.opacity(0.46),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            controller.isHoldingOriginalPreview ? VeyoTheme.ratingStar : VeyoTheme.accent.opacity(0.7),
                            lineWidth: 0.9
                        )
                    )
                    .onLongPressGesture(minimumDuration: 0.05, pressing: { pressing in
                        controller.setHoldingOriginalPreview(pressing)
                    }, perform: {})
                }
            }
            .padding(.horizontal, 14)

            // 2. Ultra-compact bottom tray (single row of tabs + single row of controls)
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    ForEach(BeautyControlTab.allCases) { tab in
                        let isSelected = activeTab == tab
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                activeTab = tab
                            }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            VStack(spacing: 4) {
                                Text(tab.title)
                                    .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.55))
                                Rectangle()
                                    .fill(isSelected ? VeyoTheme.accent : Color.clear)
                                    .frame(width: 18, height: 2)
                                    .clipShape(Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    if controller.isFaceSlimEnabled || controller.isBeautyMakeupEnabled {
                        Circle()
                            .fill(controller.isFaceDetectedForBeauty ? VeyoTheme.accent : Color.white.opacity(0.3))
                            .frame(width: 6, height: 6)
                    }

                    if controller.hasActiveBeautyEffects {
                        Button {
                            controller.resetBeautyEffects()
                        } label: {
                            Text("重置")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            controller.isBeautyDrawerOpen = false
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                // Single-row tab content
                switch activeTab {
                case .look:
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            lookCard(
                                title: "原图",
                                swatch: Color.white.opacity(0.28),
                                isSelected: controller.selectedBeautyLook == nil && !controller.hasActiveBeautyEffects
                            ) {
                                controller.selectBeautyLook(nil)
                            }

                            ForEach(CameraBeautyLook.allCases) { look in
                                let rgb = look.swatchRGB
                                lookCard(
                                    title: look.title,
                                    swatch: Color(red: rgb.0, green: rgb.1, blue: rgb.2),
                                    isSelected: controller.selectedBeautyLook == look
                                ) {
                                    controller.selectBeautyLook(look)
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                    }

                case .skin:
                    singleFeatureBar(
                        title: "美颜磨皮 · 去黄冷白",
                        icon: "wand.and.stars",
                        isOn: controller.isBeautyEnabled
                    ) {
                        controller.toggleOneTapBeauty()
                    }

                case .makeup:
                    singleFeatureBar(
                        title: "自然微妆 · 唇釉腮红亮眼",
                        icon: "drop.fill",
                        isOn: controller.isBeautyMakeupEnabled
                    ) {
                        controller.toggleOneTapMakeup()
                    }

                case .slim:
                    singleFeatureBar(
                        title: controller.isFaceDetectedForBeauty ? "瘦脸微调 · 已锁定人脸" : "瘦脸微调 · 寻找人脸中",
                        icon: "face.smiling",
                        isOn: controller.isFaceSlimEnabled
                    ) {
                        controller.toggleOneTapFaceSlim()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(.white.opacity(0.12), lineWidth: 0.75)
            )
            .padding(.horizontal, 10)
        }
    }

    private func lookCard(
        title: String,
        swatch: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [swatch.opacity(0.55), Color.black.opacity(0.55)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Circle()
                        .fill(swatch)
                        .frame(width: 12, height: 12)
                        .shadow(color: swatch.opacity(0.75), radius: 4)
                }
                .frame(width: 52, height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isSelected ? VeyoTheme.accent : .white.opacity(0.22), lineWidth: isSelected ? 1.8 : 0.75)
                )

                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? VeyoTheme.accent : .white.opacity(0.9))
                    .lineLimit(1)
            }
            .frame(width: 56)
        }
        .buttonStyle(.plain)
    }

    private func singleFeatureBar(
        title: String,
        icon: String,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isOn ? VeyoTheme.accent : .white.opacity(0.6))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
            }

            Spacer()

            Button(action: action) {
                Text(isOn ? "已开启" : "点击开启")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isOn ? VeyoTheme.onAccent : .white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(isOn ? VeyoTheme.accent : Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(height: 48)
    }
}
