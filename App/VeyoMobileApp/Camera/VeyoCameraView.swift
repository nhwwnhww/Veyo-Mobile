import SwiftUI
import UIKit
import VeyoMobileCore

struct VeyoCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DarkroomViewModel
    @State private var controller: VeyoCameraController
    @State private var isShowingSettingsSheet = false
    @State private var isShowingApertureBar = false
    @State private var evDragStartBias: Double = 0
    @State private var isDraggingEV: Bool = false

    init(viewModel: DarkroomViewModel) {
        self._viewModel = Bindable(viewModel)
        self._controller = State(initialValue: VeyoCameraController(photoEngine: viewModel.photoEngine))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 8)

                viewfinderSection
                    .frame(maxWidth: .infinity)

                Spacer(minLength: 6)

                bottomDock
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task {
            await controller.start(viewModel: viewModel)
        }
        .onDisappear {
            controller.stop()
        }
        .sheet(isPresented: $isShowingSettingsSheet) {
            cameraSettingsSheet
                .presentationDetents([.height(360)])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Top Control Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(width: 34, height: 34)
                    .background(VeyoTheme.surface.opacity(0.85), in: Circle())
            }
            .buttonStyle(.plain)

            // Target album selector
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
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(VeyoTheme.surface.opacity(0.85), in: Capsule())
                .overlay(
                    Capsule().stroke(VeyoTheme.border.opacity(0.8), lineWidth: 0.75)
                )
            }

            Spacer(minLength: 4)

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
                Text(controller.captureFormat.shortLabel)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(controller.captureFormat == .raw ? VeyoTheme.ratingStar : VeyoTheme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.surface.opacity(0.9), in: Capsule())
                    .overlay(
                        Capsule().stroke(
                            controller.captureFormat == .raw ? VeyoTheme.ratingStar.opacity(0.6) : VeyoTheme.border,
                            lineWidth: 0.9
                        )
                    )
            }

            // HDR toggle
            Button {
                controller.isHDREnabled.toggle()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Text("HDR")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(controller.isHDREnabled ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        controller.isHDREnabled ? VeyoTheme.accent : VeyoTheme.surface.opacity(0.85),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)

            // Flash toggle
            if controller.supportsFlash {
                Button {
                    controller.cycleFlashMode()
                } label: {
                    Image(systemName: controller.flashMode.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(controller.flashMode == .on ? VeyoTheme.ratingStar : VeyoTheme.textPrimary)
                        .frame(width: 32, height: 32)
                        .background(VeyoTheme.surface.opacity(0.85), in: Circle())
                }
                .buttonStyle(.plain)
            }

            // More settings
            Button {
                isShowingSettingsSheet = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(width: 32, height: 32)
                    .background(VeyoTheme.surface.opacity(0.85), in: Circle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Viewfinder

    private var viewfinderSection: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if controller.isAuthorized {
                    VeyoCameraMetalView(
                        photoEngine: viewModel.photoEngine,
                        previewState: controller.previewState,
                        isHDREnabled: controller.isHDREnabled
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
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
                                if !isDraggingEV {
                                    isDraggingEV = true
                                    evDragStartBias = controller.evBias
                                }
                                let deltaY = -Double(value.translation.height) / 140.0
                                controller.adjustEVBias(evDragStartBias + deltaY * 2.0)
                            }
                            .onEnded { _ in
                                isDraggingEV = false
                            }
                    )
                } else {
                    permissionFallbackView
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                // Aspect ratio mask overlay
                if controller.aspectRatio != .fourThree {
                    aspectRatioMaskOverlay(in: size, aspect: controller.aspectRatio)
                        .allowsHitTesting(false)
                }

                // Rule of thirds grid
                if controller.showGrid && controller.isAuthorized {
                    ruleOfThirdsGrid
                        .allowsHitTesting(false)
                }

                // Horizon level
                if controller.showLevel && controller.isAuthorized {
                    horizonLevelIndicator
                        .allowsHitTesting(false)
                }

                // Focus reticle + EV readout
                if let focusPoint = controller.focusPointNormalized {
                    focusReticleView(at: focusPoint, in: size)
                        .allowsHitTesting(false)
                }

                // Shutter flash overlay
                if controller.shutterFlashOpacity > 0.01 {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(controller.shutterFlashOpacity))
                        .allowsHitTesting(false)
                }

                // Floating top overlays inside viewfinder (Active Preset + Pro Telemetry)
                VStack {
                    HStack(alignment: .top, spacing: 8) {
                        if controller.selectedPresetID != nil {
                            activePresetBadge
                        }
                        Spacer()
                        if controller.shootingMode == .pro {
                            proTelemetryBadge
                        } else if controller.isPortraitDepthEnabled {
                            portraitDepthBadge
                        }
                    }
                    .padding(10)

                    Spacer()

                    if let msg = controller.statusMessage {
                        Text(msg)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .padding(.bottom, 10)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .padding(.horizontal, 6)
    }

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
        .background(VeyoTheme.canvas)
    }

    private var activePresetBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(VeyoTheme.accent)
                .frame(width: 6, height: 6)
            Text(controller.isHoldingOriginalPreview ? "原片对比" : "\(controller.selectedPresetName) · \(Int((controller.presetIntensity * 100).rounded()))%")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.62), in: Capsule())
        .overlay(
            Capsule().stroke(VeyoTheme.accent.opacity(0.5), lineWidth: 0.75)
        )
        .onLongPressGesture(minimumDuration: 0.08, pressing: { pressing in
            controller.setHoldingOriginalPreview(pressing)
        }, perform: {})
    }

    private var proTelemetryBadge: some View {
        let t = controller.telemetry
        return HStack(spacing: 6) {
            Text(controller.isPortraitDepthEnabled ? controller.selectedApertureStop.label : t.formattedAperture)
            Text("ISO \(Int(t.iso.rounded()))")
            Text(t.formattedShutter)
            Text("\(Int(t.whiteBalanceKelvin.rounded()))K")
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(VeyoTheme.textPrimary.opacity(0.92))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.6), in: Capsule())
    }

    private var portraitDepthBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "f.cursive.circle.fill")
                .font(.system(size: 11))
            Text(controller.selectedApertureStop.label)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(VeyoTheme.onAccent)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(VeyoTheme.accent, in: Capsule())
    }

    private func aspectRatioMaskOverlay(in size: CGSize, aspect: CameraAspectRatio) -> some View {
        let targetRatio = aspect.portraitWidthOverHeight // width / height
        let currentRatio = size.width / max(1, size.height)
        return ZStack {
            if targetRatio > currentRatio {
                // Shorter height (e.g. 1:1 inside 3:4): top & bottom letterbox bars
                let activeHeight = size.width / targetRatio
                let barHeight = max(0, (size.height - activeHeight) * 0.5)
                VStack(spacing: 0) {
                    Color.black.opacity(0.58).frame(height: barHeight)
                    Spacer()
                    Color.black.opacity(0.58).frame(height: barHeight)
                }
            } else {
                // Narrower width (e.g. 9:16 or 2:3 inside 3:4): left & right pillarbox bars
                let activeWidth = size.height * targetRatio
                let barWidth = max(0, (size.width - activeWidth) * 0.5)
                HStack(spacing: 0) {
                    Color.black.opacity(0.58).frame(width: barWidth)
                    Spacer()
                    Color.black.opacity(0.58).frame(width: barWidth)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
        }
    }

    private var horizonLevelIndicator: some View {
        let isLevel = abs(controller.rollDegrees) < 1.2
        return ZStack {
            HStack(spacing: 54) {
                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 14, height: 1)
                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 14, height: 1)
            }
            Rectangle()
                .fill(isLevel ? VeyoTheme.accent : Color.white.opacity(0.8))
                .frame(width: 44, height: isLevel ? 1.8 : 1.1)
                .rotationEffect(.degrees(-controller.rollDegrees))
                .animation(.linear(duration: 0.06), value: controller.rollDegrees)
        }
    }

    private func focusReticleView(at normalized: CGPoint, in size: CGSize) -> some View {
        let x = normalized.x * size.width
        let y = normalized.y * size.height
        return VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(VeyoTheme.accent, lineWidth: 1.5)
                    .frame(width: 64, height: 64)
                if controller.isFocusLocked {
                    Text("AE/AF 锁定")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(VeyoTheme.accent, in: Capsule())
                        .offset(y: -42)
                }
            }
            if abs(controller.evBias) > 0.05 || isDraggingEV {
                Text(String(format: "EV %+.1f", controller.evBias))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.65), in: Capsule())
            }
        }
        .position(x: x, y: y)
    }

    // MARK: - Bottom Control Dock

    private var bottomDock: some View {
        VStack(spacing: 10) {
            // 1. Optional aperture stop bar when user taps f/ button
            if isShowingApertureBar && controller.supportsPortraitDepth && controller.isPortraitDepthEnabled {
                apertureSelectorStrip
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // 2. Pro manual controls strip (only in Pro mode)
            if controller.shootingMode == .pro {
                proControlPanel
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // 3. Collapsible Live Preset Drawer
            if controller.isPresetDrawerOpen {
                livePresetDrawer
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                // Zoom focal length + optional aperture pill
                lensAndApertureStrip
            }

            // 4. Mode switcher (普通 / 专业)
            modeSwitcherRow

            // 5. Main shutter row
            shutterRow
                .padding(.horizontal, 22)
                .padding(.bottom, 10)
        }
        .padding(.top, 6)
        .background(Color.black.opacity(0.92).ignoresSafeArea(edges: .bottom))
    }

    private var lensAndApertureStrip: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(controller.zoomPresets) { preset in
                    let isSelected = abs(controller.currentDisplayZoom - preset.displayFactor) < 0.15
                    Button {
                        controller.selectZoomPreset(preset)
                    } label: {
                        Text(isSelected ? formattedZoomLabel(controller.currentDisplayZoom) : preset.label)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .frame(minWidth: 34, minHeight: 28)
                            .padding(.horizontal, 4)
                            .background(
                                isSelected ? VeyoTheme.accent : VeyoTheme.surface.opacity(0.75),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(VeyoTheme.surface.opacity(0.55), in: Capsule())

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
                    HStack(spacing: 3) {
                        Image(systemName: "f.cursive")
                            .font(.system(size: 11, weight: .bold))
                        if controller.isPortraitDepthEnabled {
                            Text(String(format: "%.1f", controller.selectedApertureStop.rawValue))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                    }
                    .foregroundStyle(controller.isPortraitDepthEnabled ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        controller.isPortraitDepthEnabled ? VeyoTheme.accent : VeyoTheme.surface.opacity(0.65),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var apertureSelectorStrip: some View {
        HStack(spacing: 6) {
            Text("光圈景深")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)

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
                                .foregroundStyle(selected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(selected ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(VeyoTheme.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 14)
    }

    private var proControlPanel: some View {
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
                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? VeyoTheme.accent : VeyoTheme.controlSurface.opacity(0.85),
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
                        .background(VeyoTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            proParameterSlider
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(VeyoTheme.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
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
            // Log-scale shutter slider for smooth precision across 1/8000s ... 1/2s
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

    private var livePresetDrawer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    controller.selectOriginalPreset()
                } label: {
                    Text("原片")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(controller.selectedPresetID == nil ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            controller.selectedPresetID == nil ? VeyoTheme.accent : VeyoTheme.controlSurface,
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
                            .foregroundStyle(isSelected ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? VeyoTheme.controlSurface : Color.clear,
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
                    .foregroundStyle(VeyoTheme.textMuted)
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
        .background(VeyoTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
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
                            colors: [VeyoTheme.controlSurface, VeyoTheme.canvas],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "camera.filters")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textMuted)
                    }
                }
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 2 : 0.75)
                )

                Text(preset.name)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .lineLimit(1)
                    .frame(width: 62)
            }
        }
        .buttonStyle(.plain)
    }

    private var modeSwitcherRow: some View {
        HStack(spacing: 22) {
            ForEach(CameraShootingMode.allCases) { mode in
                let isSelected = controller.shootingMode == mode
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        controller.shootingMode = mode
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    VStack(spacing: 3) {
                        Text(mode.title)
                            .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textMuted)
                        Circle()
                            .fill(isSelected ? VeyoTheme.accent : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var shutterRow: some View {
        HStack(alignment: .center) {
            // Bottom-left: last capture thumbnail -> jump directly into DarkroomView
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
                            .frame(width: 50, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(VeyoTheme.accent.opacity(0.85), lineWidth: 1.5)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(VeyoTheme.surface)
                            .frame(width: 50, height: 50)
                            .overlay(
                                Image(systemName: "photo")
                                    .font(.callout)
                                    .foregroundStyle(VeyoTheme.textMuted)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                    }

                    if controller.sessionCaptureCount > 0 {
                        Text("\(controller.sessionCaptureCount)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(VeyoTheme.accent, in: Capsule())
                            .offset(x: 6, y: -6)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(controller.lastCapture == nil)

            Spacer()

            // Center: Shutter button
            Button {
                controller.triggerCapture(viewModel: viewModel)
            } label: {
                let ringColor: Color = switch controller.captureFormat {
                case .raw: VeyoTheme.ratingStar
                case .live: VeyoTheme.accent
                case .heif: Color.white
                }
                ZStack {
                    Circle()
                        .stroke(ringColor, lineWidth: 3.5)
                        .frame(width: 74, height: 74)
                    Circle()
                        .fill(controller.isCapturing ? VeyoTheme.accent : Color.white)
                        .frame(width: controller.isCapturing ? 56 : 62, height: controller.isCapturing ? 56 : 62)
                        .animation(.easeOut(duration: 0.1), value: controller.isCapturing)
                }
            }
            .buttonStyle(.plain)
            .disabled(!controller.isAuthorized || controller.isCapturing)

            Spacer()

            // Right: Preset drawer toggle + Camera flip
            HStack(spacing: 10) {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        controller.isPresetDrawerOpen.toggle()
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
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(controller.isPresetDrawerOpen || hasPreset ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(
                            controller.isPresetDrawerOpen || hasPreset ? VeyoTheme.accent : VeyoTheme.surface,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)

                Button {
                    controller.toggleFrontBackCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(VeyoTheme.surface, in: Circle())
                }
                .buttonStyle(.plain)
            }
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

    // MARK: - Helpers

    private func formattedZoomLabel(_ factor: CGFloat) -> String {
        if factor < 0.95 {
            return String(format: "%.1fx", factor)
        }
        if abs(factor - factor.rounded()) < 0.08 {
            return "\(Int(factor.rounded()))x"
        }
        return String(format: "%.1fx", factor)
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
